import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../../../i18n/strings.g.dart';
import '../../models/file_operation.dart';
import '../safe_file_replace.dart';
import 'fs_worker_utils.dart';

void moveWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  final allPaths = <String>[];
  final sourceRoots = <String>{};
  final sourceRootOrder = <String>[];
  final sourceRootCounts = <String, int>{};
  final sourceRootBytes = <String, int>{};
  final visitedDirs = <String>{};
  int totalFiles = 0;
  int totalBytes = 0;
  int processedBytes = 0;
  final conflicts = <ConflictInfo>[];
  Map<String, ConflictResolution> resolutions = {};
  final runtimeResolutions = <String, ConflictResolution>{};
  final pendingConflicts = <String, ConflictInfo>{};
  final promptedSet = <String>{};
  ConflictResolution? runtimeApplyAll;
  Completer<void>? decisionWaker;
  final errors = <TaskError>[];
  String? destination;
  int processedFiles = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;

  void emitPrompt(ConflictInfo info) {
    if (promptedSet.add(info.sourcePath)) {
      mainSendPort.send(ConflictPromptMessage(conflict: info));
    }
  }

  void wakeDecisions() {
    final w = decisionWaker;
    decisionWaker = null;
    w?.complete();
  }

  void maybeReport(String currentFile) {
    if (reportClock.elapsedMilliseconds - lastReportMs >=
        progressReportIntervalMs) {
      mainSendPort.send(
        ProgressMessage(
          processedFiles: processedFiles,
          processedBytes: processedBytes,
          currentFile: currentFile,
        ),
      );
      lastReportMs = reportClock.elapsedMilliseconds;
    }
  }

  Future<void> scanEntity(String src, String dest) async {
    final name = src.split(Platform.pathSeparator).last;
    final targetPath = '$dest${Platform.pathSeparator}$name';

    final type = FileSystemEntity.typeSync(src);
    if (type == FileSystemEntityType.notFound) {
      errors.add(TaskError(path: src, message: t.errors.notFound));
      mainSendPort.send(ErrorMessage(path: src, message: t.errors.notFound));

      return;
    }
    if (type == FileSystemEntityType.directory) {
      allPaths.add(src);
      totalFiles++;
      var rootBytes = 0;
      await _scanDirForMove(
        Directory(src),
        targetPath,
        visitedDirs,
        (path, _) {
          allPaths.add(path);
          totalFiles++;
          if (FileSystemEntity.typeSync(path, followLinks: false) ==
              FileSystemEntityType.file) {
            try {
              final sz = FileStat.statSync(path).size;
              rootBytes += sz;
              totalBytes += sz;
            } catch (e) {
              final msg = friendlyFsError(e);
              errors.add(TaskError(path: path, message: msg));
              mainSendPort.send(ErrorMessage(path: path, message: msg));
            }
          }
        },
        (errorPath, errorMsg) {
          errors.add(TaskError(path: errorPath, message: errorMsg));
          mainSendPort.send(ErrorMessage(path: errorPath, message: errorMsg));
        },
        () => cancelled,
      );
      final dirTargetStat = FileStat.statSync(targetPath);
      if (dirTargetStat.type != FileSystemEntityType.notFound) {
        try {
          final targetStat = dirTargetStat;
          final sourceStat = FileStat.statSync(src);
          conflicts.add(
            ConflictInfo(
              sourcePath: src,
              targetPath: targetPath,
              name: name,
              sourceSize: sourceStat.size,
              targetSize: targetStat.size,
              sourceModified: sourceStat.modified,
              targetModified: targetStat.modified,
            ),
          );
        } catch (e) {
          errors.add(TaskError(path: src, message: friendlyFsError(e)));
          mainSendPort.send(
            ErrorMessage(path: src, message: friendlyFsError(e)),
          );
        }
      }
      sourceRootBytes[src] = rootBytes;
    } else {
      try {
        allPaths.add(src);
        totalFiles++;
        try {
          final sz = FileStat.statSync(src).size;
          sourceRootBytes[src] = sz;
          totalBytes += sz;
        } catch (e) {
          final msg = friendlyFsError(e);
          errors.add(TaskError(path: src, message: msg));
          mainSendPort.send(ErrorMessage(path: src, message: msg));
        }
        final targetStat = FileStat.statSync(targetPath);
        if (targetStat.type != FileSystemEntityType.notFound) {
          final sourceStat = FileStat.statSync(src);
          conflicts.add(
            ConflictInfo(
              sourcePath: src,
              targetPath: targetPath,
              name: name,
              sourceSize: sourceStat.size,
              targetSize: targetStat.size,
              sourceModified: sourceStat.modified,
              targetModified: targetStat.modified,
            ),
          );
        }
      } catch (e) {
        errors.add(TaskError(path: src, message: friendlyFsError(e)));
        mainSendPort.send(ErrorMessage(path: src, message: friendlyFsError(e)));
      }
    }
  }

  String mapDestination(String srcPath, String dest) {
    final sep = Platform.pathSeparator;
    final srcRoot = findSourceRoot(srcPath, sourceRoots);
    if (srcRoot != null) {
      final srcName = srcRoot.split(sep).last;
      final relative = srcPath.substring(srcRoot.length);

      return '$dest$sep$srcName$relative';
    }
    final name = srcPath.split(sep).last;

    return '$dest$sep$name';
  }

  ConflictInfo buildConflictInfo(String src, String dst) {
    final targetStat = FileStat.statSync(dst);
    final sourceStat = FileStat.statSync(src);

    return ConflictInfo(
      sourcePath: src,
      targetPath: dst,
      name: src.split(Platform.pathSeparator).last,
      sourceSize: sourceStat.size,
      targetSize: targetStat.size,
      sourceModified: sourceStat.modified,
      targetModified: targetStat.modified,
    );
  }

  Future<bool> processMoveRoot(String srcPath) async {
    var resolution =
        runtimeApplyAll ?? runtimeResolutions[srcPath] ?? resolutions[srcPath];
    if (resolution == ConflictResolution.skip) {
      return true;
    }

    var dstPath = mapDestination(srcPath, destination!);
    if (resolution == ConflictResolution.rename) {
      dstPath = uniqueSiblingName(dstPath);
    }

    final credit = sourceRootBytes[srcPath] ?? 0;
    void onBytes(int d) {
      processedBytes += d;
      maybeReport(srcPath.split(Platform.pathSeparator).last);
    }

    try {
      final targetType = FileSystemEntity.typeSync(dstPath, followLinks: false);
      if (resolution != ConflictResolution.overwrite &&
          targetType != FileSystemEntityType.notFound) {
        final info = buildConflictInfo(srcPath, dstPath);
        pendingConflicts[srcPath] = info;
        emitPrompt(info);

        return false;
      }
      if (resolution == ConflictResolution.overwrite &&
          targetType != FileSystemEntityType.notFound) {
        final tempDstPath = SafeFileReplace.temporarySiblingPath(dstPath);
        await _moveEntity(
          srcPath,
          tempDstPath,
          () => cancelled,
          null,
          renameCreditBytes: credit,
          onBytes: onBytes,
        );
        if (cancelled) return true;
        if (targetType == FileSystemEntityType.file ||
            targetType == FileSystemEntityType.link) {
          SafeFileReplace.replaceWithFile(tempDstPath, dstPath);
        } else {
          deleteExistingEntity(dstPath);
          await _moveEntity(tempDstPath, dstPath, () => false, null);
        }

        return true;
      }
      final dstDir = dstPath.substring(
        0,
        dstPath.lastIndexOf(Platform.pathSeparator),
      );
      if (!Directory(dstDir).existsSync()) {
        Directory(dstDir).createSync(recursive: true);
      }
      await _moveEntity(
        srcPath,
        dstPath,
        () => cancelled,
        null,
        renameCreditBytes: credit,
        onBytes: onBytes,
      );
    } catch (e) {
      errors.add(TaskError(path: srcPath, message: friendlyFsError(e)));
    }

    return true;
  }

  Future<void> executeMove() async {
    for (final c in conflicts) {
      pendingConflicts[c.sourcePath] = c;
      if (!resolutions.containsKey(c.sourcePath)) {
        emitPrompt(c);
      }
    }
    while (!cancelled &&
        pendingConflicts.keys.any(
          (s) =>
              runtimeApplyAll == null &&
              runtimeResolutions[s] == null &&
              resolutions[s] == null,
        )) {
      decisionWaker = Completer<void>();
      await decisionWaker!.future;
    }

    for (final srcPath in sourceRootOrder) {
      if (cancelled) break;

      if (pendingConflicts.containsKey(srcPath) &&
          runtimeApplyAll == null &&
          runtimeResolutions[srcPath] == null &&
          resolutions[srcPath] == null) {
        continue;
      }

      final handled = await processMoveRoot(srcPath);
      if (handled) {
        pendingConflicts.remove(srcPath);
        processedFiles += sourceRootCounts[srcPath] ?? 1;
        if (processedFiles > totalFiles) processedFiles = totalFiles;
        maybeReport(srcPath.split(Platform.pathSeparator).last);
        await Future.delayed(Duration.zero);
      }
    }

    while (pendingConflicts.isNotEmpty && !cancelled) {
      final resolvable = pendingConflicts.keys
          .where(
            (s) =>
                runtimeApplyAll != null ||
                runtimeResolutions[s] != null ||
                resolutions[s] != null,
          )
          .toList();
      if (resolvable.isEmpty) {
        decisionWaker = Completer<void>();
        await decisionWaker!.future;
        continue;
      }
      for (final srcPath in resolvable) {
        if (cancelled) break;
        final handled = await processMoveRoot(srcPath);
        if (handled) {
          pendingConflicts.remove(srcPath);
          processedFiles += sourceRootCounts[srcPath] ?? 1;
          if (processedFiles > totalFiles) processedFiles = totalFiles;
          maybeReport(srcPath.split(Platform.pathSeparator).last);
          await Future.delayed(Duration.zero);
        }
      }
    }

    mainSendPort.send(
      ProgressMessage(
        processedFiles: processedFiles,
        processedBytes: processedBytes,
        currentFile: '',
      ),
    );
    mainSendPort.send(TaskDoneMessage(cancelled: cancelled, errors: errors));
    workerReceivePort.close();
  }

  workerReceivePort.listen((msg) async {
    try {
      if (msg is StartCommand) {
        destination = msg.destination;
        for (final src in msg.sources) {
          if (cancelled) break;
          sourceRoots.add(src);
          sourceRootOrder.add(src);
          final before = totalFiles;
          await scanEntity(src, destination!);
          sourceRootCounts[src] = totalFiles - before;
        }
        if (cancelled) {
          mainSendPort.send(TaskDoneMessage(cancelled: true, errors: errors));
          workerReceivePort.close();

          return;
        }
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: totalFiles,
            totalBytes: totalBytes,
            allPaths: allPaths,
            conflicts: conflicts,
          ),
        );
      } else if (msg is ExecuteCommand) {
        resolutions = msg.resolutions;
        executeMove().catchError((e, st) {
          mainSendPort.send(
            TaskDoneMessage(
              cancelled: cancelled,
              errors: [
                ...errors,
                TaskError(path: '', message: friendlyFsError(e)),
              ],
            ),
          );
          workerReceivePort.close();
        });
      } else if (msg is ConflictDecisionCommand) {
        if (msg.applyToAll) runtimeApplyAll = msg.resolution;
        runtimeResolutions[msg.sourcePath] = msg.resolution;
        wakeDecisions();
      } else if (msg is CancelCommand) {
        cancelled = true;
        wakeDecisions();
      }
    } catch (e) {
      mainSendPort.send(
        TaskDoneMessage(
          cancelled: cancelled,
          errors: [
            ...errors,
            TaskError(path: '', message: friendlyFsError(e)),
          ],
        ),
      );
      workerReceivePort.close();
    }
  });
}

Future<void> _scanDirForMove(
  Directory dir,
  String dest,
  Set<String> visited,
  void Function(String path, ConflictInfo? conflict) onEntry,
  void Function(String path, String message) onError,
  bool Function() isCancelled,
) async {
  if (isCancelled()) return;
  final canonical = resolveCanonicalPath(dir.path);
  if (!visited.add(canonical)) return;
  try {
    var counter = 0;
    for (final entity in dir.listSync(followLinks: false)) {
      if (isCancelled()) return;
      final name = entity.path.split(Platform.pathSeparator).last;
      final targetPath = '$dest${Platform.pathSeparator}$name';
      if (entity is Link) {
        onEntry(entity.path, null);
        continue;
      } else if (entity is Directory) {
        await _scanDirForMove(
          entity,
          targetPath,
          visited,
          onEntry,
          onError,
          isCancelled,
        );
      } else {
        try {
          ConflictInfo? conflict;
          final targetStat = FileStat.statSync(targetPath);
          if (targetStat.type != FileSystemEntityType.notFound) {
            final sourceStat = FileStat.statSync(entity.path);
            conflict = ConflictInfo(
              sourcePath: entity.path,
              targetPath: targetPath,
              name: name,
              sourceSize: sourceStat.size,
              targetSize: targetStat.size,
              sourceModified: sourceStat.modified,
              targetModified: targetStat.modified,
            );
          }
          onEntry(entity.path, conflict);
        } catch (e) {
          onError(entity.path, friendlyFsError(e));
        }
      }
      if ((++counter & 0x3F) == 0) {
        await Future.delayed(Duration.zero);
      }
    }
  } catch (e) {
    onError(dir.path, friendlyFsError(e));
  }
}

Future<void> _moveEntity(
  String src,
  String dst,
  bool Function() isCancelled,
  void Function(String currentName)? onProgress, {
  int renameCreditBytes = 0,
  void Function(int delta)? onBytes,
}) async {
  final type = FileSystemEntity.typeSync(src, followLinks: false);
  if (type == FileSystemEntityType.link) {
    await withTransientRetry(() {
      final target = Link(src).targetSync();
      Link(dst).createSync(target);
      Link(src).deleteSync();
    });

    return;
  }
  if (type == FileSystemEntityType.directory) {
    try {
      await withTransientRetry(
        () => Directory(src).renameSync(dst),
        retryCrossDevice: false,
      );
      onBytes?.call(renameCreditBytes);
    } on FileSystemException {
      await copyDirectoryRecursive(
        Directory(src),
        Directory(dst),
        isCancelled,
        onProgress,
        onBytes,
      );
      if (isCancelled()) return;
      await withTransientRetry(
        () => Directory(src).deleteSync(recursive: true),
      );
    }
  } else {
    try {
      await withTransientRetry(
        () => File(src).renameSync(dst),
        retryCrossDevice: false,
      );
      onBytes?.call(renameCreditBytes);
    } on FileSystemException {
      await copyFileWithRetry(
        File(src),
        dst,
        onProgress: onBytes == null ? null : (n) => onBytes(n),
        isCancelled: isCancelled,
      );
      if (isCancelled()) {
        return;
      }
      await withTransientRetry(() => File(src).deleteSync());
    }
  }
}
