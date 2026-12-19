import '../../core/archive/archive_path.dart';
import '../../core/fs/file_system_service.dart';
import '../../core/fs/sftp_fs.dart';
import '../../core/logging/app_logger.dart';
import '../../core/platform/platform_paths.dart';
import '../operations/operation_store.dart';

class MultiRenameOutcome {
  final int succeeded;
  final int invalid;
  final int collision;
  final int other;
  final bool blocked;

  const MultiRenameOutcome({
    required this.succeeded,
    required this.invalid,
    required this.collision,
    required this.other,
    this.blocked = false,
  });

  const MultiRenameOutcome.empty()
    : succeeded = 0,
      invalid = 0,
      collision = 0,
      other = 0,
      blocked = false;

  int get failed => invalid + collision + other;
  int get total => succeeded + failed;
}

typedef MultiRenameProgressCallback =
    void Function(int processed, int total, String currentName);

class _MutableOutcome {
  int succeeded = 0;
  int invalid = 0;
  int collision = 0;
  int other = 0;

  MultiRenameOutcome freeze() => MultiRenameOutcome(
    succeeded: succeeded,
    invalid: invalid,
    collision: collision,
    other: other,
  );
}

class _LocalRenameOp {
  final String physicalOld;
  final String physicalNew;
  final String newName;

  const _LocalRenameOp({
    required this.physicalOld,
    required this.physicalNew,
    required this.newName,
  });
}

class _SftpRenameOp {
  final String oldPath;
  final String newPath;

  const _SftpRenameOp({required this.oldPath, required this.newPath});
}

class MultiRenameExecutor {
  final OperationStore operationStore;
  final String Function() currentPath;
  final String Function(String logical) toPhysical;
  final Future<ArchiveLocation?> Function(String path) archiveLocationFor;

  const MultiRenameExecutor({
    required this.operationStore,
    required this.currentPath,
    required this.toPhysical,
    required this.archiveLocationFor,
  });

  Future<MultiRenameOutcome> execute(
    List<({String path, String newName})> renames, {
    MultiRenameProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) async {
    var processed = 0;
    final total = renames.length;
    var cancelled = false;

    bool shouldStop() {
      cancelled = cancelled || (isCancelled?.call() ?? false);

      return cancelled;
    }

    void report(String currentName) {
      if (total <= 0) return;
      processed++;
      if (processed > total) processed = total;
      onProgress?.call(processed, total, currentName);
    }

    final localOrSmb = <({String path, String newName})>[];
    final sftp = <({String path, String newName})>[];
    final archive = <({ArchiveLocation loc, String oldPath, String newName})>[];

    for (final r in renames) {
      if (shouldStop()) break;
      final loc = await archiveLocationFor(r.path);
      if (loc != null && !loc.isRoot) {
        archive.add((loc: loc, oldPath: r.path, newName: r.newName));
      } else if (PlatformPaths.isSftpUri(r.path)) {
        sftp.add(r);
      } else {
        localOrSmb.add(r);
      }
    }

    final acc = _MutableOutcome();
    await _multiRenameLocal(localOrSmb, acc, report, shouldStop);
    if (!shouldStop()) {
      await _multiRenameSftp(sftp, acc, report, shouldStop);
    }
    if (!shouldStop()) {
      _multiRenameArchive(archive, acc, report, shouldStop);
    }

    return acc.freeze();
  }

  Future<void> _multiRenameLocal(
    List<({String path, String newName})> renames,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) async {
    if (renames.isEmpty) return;

    final ops = <_LocalRenameOp>[];
    for (final r in renames) {
      if (shouldStop()) return;
      final physicalOld = toPhysical(r.path);
      final dir = PlatformPaths.parentOf(physicalOld);
      final physicalNew = '$dir${PlatformPaths.separator}${r.newName}';
      if (!PlatformPaths.isValidFileName(r.newName)) {
        acc.invalid++;
        report(r.newName);
        continue;
      }
      if (physicalOld == physicalNew) {
        report(r.newName);
        continue;
      }
      ops.add(
        _LocalRenameOp(
          physicalOld: physicalOld,
          physicalNew: physicalNew,
          newName: r.newName,
        ),
      );
    }

    if (ops.isEmpty) return;

    final sources = ops.map((o) => _norm(o.physicalOld)).toSet();
    final targetsExist = await FileSystemService.pathsExist([
      for (final op in ops) op.physicalNew,
    ]);
    final filtered = <_LocalRenameOp>[];
    for (var i = 0; i < ops.length; i++) {
      if (shouldStop()) return;
      final op = ops[i];
      if (targetsExist[i] && !sources.contains(_norm(op.physicalNew))) {
        acc.collision++;
        report(op.newName);
        continue;
      }
      filtered.add(op);
    }

    final needsTwoPhase = filtered.any(
      (o) => sources.contains(_norm(o.physicalNew)),
    );

    if (needsTwoPhase) {
      await _applyTwoPhase(filtered, acc, report, shouldStop);
    } else {
      for (final op in filtered) {
        if (shouldStop()) return;
        await _applyDirect(op, acc);
        report(op.newName);
      }
    }
  }

  Future<void> _applyDirect(_LocalRenameOp op, _MutableOutcome acc) async {
    final r = await FileSystemService.renameAsync(op.physicalOld, op.newName);
    switch (r) {
      case RenameSuccess():
        acc.succeeded++;
      case RenameAlreadyExists():
        acc.collision++;
      case RenameInvalidName():
        acc.invalid++;
      case RenameError():
        acc.other++;
      case RenameNoChange():
        break;
    }
  }

  Future<void> _applyTwoPhase(
    List<_LocalRenameOp> ops,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final staged = <({String tempPath, String finalName})>[];
    for (var i = 0; i < ops.length; i++) {
      if (shouldStop()) return;
      final op = ops[i];
      final tempName = '.waydir-rename-$stamp-$i.tmp';
      final dir = PlatformPaths.parentOf(op.physicalOld);
      final tempPath = '$dir${PlatformPaths.separator}$tempName';
      final r = await FileSystemService.renameAsync(op.physicalOld, tempName);
      if (r is RenameSuccess) {
        staged.add((tempPath: tempPath, finalName: op.newName));
      } else {
        switch (r) {
          case RenameAlreadyExists():
            acc.collision++;
          case RenameInvalidName():
            acc.invalid++;
          case RenameError():
            acc.other++;
          default:
            acc.other++;
        }
        report(op.newName);
      }
    }
    for (final s in staged) {
      if (shouldStop()) return;
      final r = await FileSystemService.renameAsync(s.tempPath, s.finalName);
      if (r is RenameSuccess) {
        acc.succeeded++;
      } else {
        acc.other++;
      }
      report(s.finalName);
    }
  }

  Future<void> _multiRenameSftp(
    List<({String path, String newName})> renames,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) async {
    if (renames.isEmpty) return;
    final fs = const SftpFs();

    final ops = <_SftpRenameOp>[];
    for (final r in renames) {
      if (shouldStop()) return;
      if (!PlatformPaths.isValidFileName(r.newName)) {
        acc.invalid++;
        report(r.newName);
        continue;
      }
      final parent = PlatformPaths.parentOf(r.path);
      final newPath = '$parent/${r.newName}';
      if (r.path == newPath) {
        report(r.newName);
        continue;
      }
      ops.add(_SftpRenameOp(oldPath: r.path, newPath: newPath));
    }

    final sources = ops.map((o) => o.oldPath).toSet();
    final filtered = <_SftpRenameOp>[];
    for (final op in ops) {
      if (shouldStop()) return;
      if (sources.contains(op.newPath)) {
        filtered.add(op);
        continue;
      }
      if (await fs.exists(op.newPath)) {
        acc.collision++;
        report(PlatformPaths.fileName(op.newPath));
        continue;
      }
      filtered.add(op);
    }

    final needsTwoPhase = filtered.any((o) => sources.contains(o.newPath));
    if (!needsTwoPhase) {
      for (final op in filtered) {
        if (shouldStop()) return;
        try {
          await fs.rename(op.oldPath, op.newPath);
          acc.succeeded++;
        } catch (e, st) {
          log.warn('navigation', 'rename failed', error: e, stack: st);
          acc.other++;
        }
        report(PlatformPaths.fileName(op.newPath));
      }

      return;
    }

    final stamp = DateTime.now().millisecondsSinceEpoch;
    final staged = <({String tempPath, String finalPath})>[];
    for (var i = 0; i < filtered.length; i++) {
      if (shouldStop()) return;
      final op = filtered[i];
      final tempPath =
          '${PlatformPaths.parentOf(op.oldPath)}/.waydir-rename-$stamp-$i.tmp';
      try {
        await fs.rename(op.oldPath, tempPath);
        staged.add((tempPath: tempPath, finalPath: op.newPath));
      } catch (e, st) {
        log.warn('navigation', 'rename staging failed', error: e, stack: st);
        acc.other++;
        report(PlatformPaths.fileName(op.newPath));
      }
    }
    for (final s in staged) {
      if (shouldStop()) return;
      try {
        await fs.rename(s.tempPath, s.finalPath);
        acc.succeeded++;
      } catch (e, st) {
        log.warn(
          'navigation',
          'rename finalization failed',
          error: e,
          stack: st,
        );
        acc.other++;
      }
      report(PlatformPaths.fileName(s.finalPath));
    }
  }

  void _multiRenameArchive(
    List<({ArchiveLocation loc, String oldPath, String newName})> renames,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) {
    for (final r in renames) {
      if (shouldStop()) return;
      if (!PlatformPaths.isValidFileName(r.newName)) {
        acc.invalid++;
        report(r.newName);
        continue;
      }
      operationStore.enqueueArchiveEdit(
        archivePath: r.loc.archivePath,
        displayDir: currentPath(),
        renameFromInner: r.loc.innerPath,
        renameToName: r.newName,
      );
      acc.succeeded++;
      report(r.newName);
    }
  }

  String _norm(String path) =>
      PlatformPaths.isWindows ? path.toLowerCase() : path;
}
