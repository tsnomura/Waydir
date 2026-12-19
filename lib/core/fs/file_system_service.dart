import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../archive/archive_passwords.dart';
import '../archive/archive_path.dart';
import '../archive/archive_temp.dart';
import '../models/file_entry.dart';
import '../open/open_service.dart';
import '../platform/platform_paths.dart';
import '../settings/settings_store.dart';
import '../terminal/terminal.dart';
import 'fs_worker_pool.dart';
import 'workers/fs_worker_utils.dart';

sealed class RenameResult {
  const RenameResult();
}

class RenameSuccess extends RenameResult {
  final String newPath;
  const RenameSuccess(this.newPath);
}

class RenameInvalidName extends RenameResult {
  const RenameInvalidName();
}

class RenameAlreadyExists extends RenameResult {
  const RenameAlreadyExists();
}

class RenameNoChange extends RenameResult {
  const RenameNoChange();
}

class RenameError extends RenameResult {
  final String message;
  const RenameError(this.message);
}

class FileSystemService {
  static Future<RenameResult> renameAsync(String oldPath, String newName) =>
      Isolate.run(() => rename(oldPath, newName));

  static Future<List<bool>> pathsExist(List<String> paths) => Isolate.run(
    () => [
      for (final path in paths)
        FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound,
    ],
  );

  static RenameResult rename(String oldPath, String newName) {
    if (!PlatformPaths.isValidFileName(newName)) {
      return const RenameInvalidName();
    }

    final newPath = p.join(p.dirname(oldPath), newName);

    if (oldPath == newPath) return const RenameNoChange();

    if (FileSystemEntity.typeSync(newPath) != FileSystemEntityType.notFound) {
      return const RenameAlreadyExists();
    }

    try {
      final type = FileSystemEntity.typeSync(oldPath, followLinks: false);
      if (type == FileSystemEntityType.link) {
        Link(oldPath).renameSync(newPath);
      } else if (type == FileSystemEntityType.directory) {
        Directory(oldPath).renameSync(newPath);
      } else {
        File(oldPath).renameSync(newPath);
      }

      return RenameSuccess(newPath);
    } on FileSystemException catch (e) {
      return RenameError(friendlyFsError(e));
    }
  }

  static Future<List<FileEntry>> listDirectory(String path) {
    final loc = ArchivePath.resolve(path);
    if (loc != null) {
      return FsWorkerPool.instance.listArchive(loc.archivePath, loc.innerPath);
    }

    return FsWorkerPool.instance.listDirectory(path);
  }

  static Future<List<FileEntry>> listRecursive(String root) =>
      FsWorkerPool.instance.listRecursive(root);

  static Future<List<bool?>> filesEqual(List<(String, String)> pairs) =>
      FsWorkerPool.instance.filesEqual(pairs);

  static Future<bool> directoryExists(String path) =>
      FsWorkerPool.instance.directoryExists(path);

  static Future<bool> isNavigable(String path) async {
    if (ArchivePath.resolve(path) != null) return true;

    return FsWorkerPool.instance.directoryExists(path);
  }

  static bool isInsideArchive(String path) {
    final loc = ArchivePath.resolve(path);

    return loc != null && !loc.isRoot;
  }

  static Set<String> archivesOf(Iterable<String> sources) => {
    for (final s in sources)
      if (ArchivePath.resolve(s) case final loc? when !loc.isRoot)
        loc.archivePath,
  };

  static Future<List<String>> materializeArchiveSources(
    List<String> sources, {
    Map<String, String> passwords = const {},
  }) async {
    if (!sources.any(isInsideArchive)) return sources;
    final staging = Directory(
      p.join(
        ArchiveTemp.stageRoot,
        DateTime.now().microsecondsSinceEpoch.toString(),
      ),
    )..createSync(recursive: true);
    final out = <String>[];
    for (final s in sources) {
      final loc = ArchivePath.resolve(s);
      if (loc == null || loc.isRoot) {
        out.add(s);
        continue;
      }
      out.add(
        await FsWorkerPool.instance.extractArchiveTree(
          loc.archivePath,
          loc.innerPath,
          staging.path,
          password: passwords[loc.archivePath],
        ),
      );
    }

    return out;
  }

  static String archiveBaseName(String archivePath) {
    var name = p.basename(archivePath);
    final lower = name.toLowerCase();
    for (final ext in const [
      '.tar.gz',
      '.tar.bz2',
      '.tar.xz',
      '.tar.zst',
      '.tar.lz',
      '.tar.lzma',
      '.tar.z',
    ]) {
      if (lower.endsWith(ext)) {
        return name.substring(0, name.length - ext.length);
      }
    }
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);

    return name;
  }

  static Future<String> uniquePathAsync(
    String desired, {
    bool isFolder = false,
  }) => Isolate.run(() => uniquePath(desired, isFolder: isFolder));

  static String uniquePath(String desired, {bool isFolder = false}) {
    bool taken(String p) =>
        FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound;
    if (!taken(desired)) return desired;
    final ext = isFolder ? '' : ArchivePath.extensionOf(p.basename(desired));
    final stem = desired.substring(0, desired.length - ext.length);
    for (var i = 1; i < 10000; i++) {
      final candidate = '$stem ($i)$ext';
      if (!taken(candidate)) return candidate;
    }

    return '$stem ${DateTime.now().microsecondsSinceEpoch}$ext';
  }

  static Future<void> openArchiveEntry(ArchiveLocation loc) async {
    final passwords = await ArchivePasswords.collect([loc.archivePath]);
    if (passwords == null) return;
    final dest = p.join(
      ArchiveTemp.openRoot,
      p.basename(loc.archivePath),
      loc.innerPath,
    );
    await FsWorkerPool.instance.extractArchiveEntry(
      loc.archivePath,
      loc.innerPath,
      dest,
      password: passwords[loc.archivePath],
    );
    await OpenService.openDefault(dest);
  }

  static Future<void> createDirectory(String path) =>
      FsWorkerPool.instance.createDirectory(path);

  static Future<void> openInTerminal(String directory) =>
      TerminalService.openInDirectory(
        directory,
        preferredId: SettingsStore.instance.terminal.value,
        customCommand: SettingsStore.instance.terminalCustomCommand.value,
      );

  static Future<void> openWithDefaultApp(String path) =>
      OpenService.openDefault(path);
}
