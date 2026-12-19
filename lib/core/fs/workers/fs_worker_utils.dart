import 'dart:async';
import 'dart:io';

import '../../../i18n/strings.g.dart';
import '../../logging/app_logger.dart';
import '../safe_file_replace.dart';

const int progressReportIntervalMs = 1000;

Future<void> copyFileWithRetry(
  File src,
  String dstPath, {
  void Function(int bytes)? onProgress,
  bool Function()? isCancelled,
  bool useAsyncIo = false,
}) async {
  await withTransientRetry(
    () => SafeFileReplace.copyFile(
      src,
      dstPath,
      onProgress: onProgress,
      isCancelled: isCancelled,
      useAsyncIo: useAsyncIo,
    ),
  );
}

Future<void> copyDirectoryRecursive(
  Directory src,
  Directory dst,
  bool Function() isCancelled,
  void Function(String currentName)? onProgress, [
  void Function(int delta)? onBytes,
]) async {
  if (!dst.existsSync()) dst.createSync(recursive: true);
  int counter = 0;
  for (final entity in src.listSync(followLinks: false)) {
    if (isCancelled()) return;
    final name = entity.path.split(Platform.pathSeparator).last;
    final newPath = '${dst.path}${Platform.pathSeparator}$name';
    if (entity is Link) {
      try {
        Link(newPath).createSync(entity.targetSync());
      } catch (e) {
        throw FileSystemException(friendlyFsError(e), newPath);
      }
    } else if (entity is Directory) {
      await copyDirectoryRecursive(
        entity,
        Directory(newPath),
        isCancelled,
        onProgress,
        onBytes,
      );
    } else if (entity is File) {
      await copyFileWithRetry(
        entity,
        newPath,
        onProgress: onBytes == null ? null : (n) => onBytes(n),
        isCancelled: isCancelled,
      );
      onProgress?.call(name);
    }
    if ((++counter & 0x3F) == 0) {
      await Future.delayed(Duration.zero);
    }
  }
}

void deleteExistingEntity(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.link) {
    try {
      Link(path).deleteSync();
    } on FileSystemException {
      Directory(path).deleteSync(recursive: false);
    }
  } else if (type == FileSystemEntityType.directory) {
    Directory(path).deleteSync(recursive: true);
  } else if (type == FileSystemEntityType.file) {
    File(path).deleteSync();
  }
}

String? findSourceRoot(String path, Set<String> sourceRoots) {
  final sep = Platform.pathSeparator;
  String? best;
  for (final candidate in sourceRoots) {
    if (path == candidate) {
      return candidate;
    }
    if (path.startsWith(candidate) &&
        path.length > candidate.length &&
        path[candidate.length] == sep) {
      if (best == null || candidate.length > best.length) {
        best = candidate;
      }
    }
  }

  return best;
}

String resolveCanonicalPath(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } catch (e, st) {
    log.warn('fs', 'canonical path resolution failed', error: e, stack: st);

    return path;
  }
}

String uniqueSiblingName(String path) {
  if (!File(path).existsSync() && !Directory(path).existsSync()) return path;
  final dir = path.substring(0, path.lastIndexOf(Platform.pathSeparator));
  final name = path.substring(path.lastIndexOf(Platform.pathSeparator) + 1);
  final dotIndex = name.lastIndexOf('.');
  for (int counter = 1; counter <= 10000; counter++) {
    final newName = dotIndex > 0
        ? '${name.substring(0, dotIndex)} ($counter)${name.substring(dotIndex)}'
        : '$name ($counter)';
    final newPath = '$dir${Platform.pathSeparator}$newName';
    if (!File(newPath).existsSync() && !Directory(newPath).existsSync()) {
      return newPath;
    }
  }

  return '$dir${Platform.pathSeparator}$name.${DateTime.now().microsecondsSinceEpoch}';
}

Future<T> withTransientRetry<T>(
  FutureOr<T> Function() operation, {
  bool retryCrossDevice = false,
}) async {
  for (var attempt = 0; ; attempt++) {
    try {
      return await Future<T>.sync(operation);
    } on FileSystemException catch (e) {
      if (attempt >= 2 || !_isTransientFsError(e, retryCrossDevice)) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 40 * (attempt + 1)));
    }
  }
}

bool _isTransientFsError(FileSystemException e, bool retryCrossDevice) {
  final code = e.osError?.errorCode;
  if (code == 1 || code == 93) return true;
  if (code == 18) return retryCrossDevice;
  final msg = e.toString();
  if (msg.contains('errno = 1') || msg.contains('errno = 93')) return true;
  if (msg.contains('errno = 18')) return retryCrossDevice;

  return false;
}

String friendlyFsError(Object e) {
  final msg = e.toString();
  if (_isPermissionError(e, msg)) return t.errors.permissionDenied;
  if (e is FileSystemException) {
    if (msg.contains('No space left') ||
        msg.contains('errno = 28') ||
        msg.contains('ERROR_DISK_FULL') ||
        msg.contains('There is not enough space')) {
      return t.errors.noSpace;
    }
    if (msg.contains('Read-only file system') ||
        msg.contains('errno = 30') ||
        msg.contains('ERROR_WRITE_PROTECT')) {
      return t.errors.readOnly;
    }
    if (msg.contains('No such file') ||
        msg.contains('errno = 2') ||
        msg.contains('ERROR_FILE_NOT_FOUND') ||
        msg.contains('ERROR_PATH_NOT_FOUND') ||
        msg.contains('The system cannot find')) {
      return t.errors.notFound;
    }
    if (msg.contains('Directory not empty') ||
        msg.contains('errno = 39') ||
        msg.contains('ERROR_DIR_NOT_EMPTY')) {
      return t.errors.notEmpty;
    }
    if (msg.contains('cross-device') ||
        msg.contains('errno = 18') ||
        msg.contains('ERROR_NOT_SAME_DEVICE')) {
      return t.errors.crossDevice;
    }
    final os = e.osError;
    if (e.message.isNotEmpty && os != null && os.message.isNotEmpty) {
      return '${e.message}: ${os.message.trim()} (${os.errorCode})';
    }
    if (e.message.isNotEmpty) return e.message;
  }
  if (msg.length > 120) return '${msg.substring(0, 117)}...';

  return msg;
}

bool _isPermissionError(Object e, String msg) {
  final lower = msg.toLowerCase();
  if (e is FileSystemException) {
    final code = e.osError?.errorCode;
    if (code == 1 || code == 5 || code == 13) return true;
  }

  return lower.contains('permission denied') ||
      lower.contains('access is denied') ||
      lower.contains('access denied') ||
      lower.contains('operation not permitted') ||
      lower.contains('error_access_denied') ||
      lower.contains('unauthorizedaccessexception') ||
      lower.contains('eacces') ||
      lower.contains('eperm') ||
      lower.contains('errno = 1') ||
      lower.contains('errno = 13');
}
