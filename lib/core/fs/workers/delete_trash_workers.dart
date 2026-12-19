import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../../i18n/strings.g.dart';
import '../../models/file_entry.dart';
import '../../models/file_operation.dart';
import '../../platform/platform_paths.dart';
import '../../platform/trash_location.dart';
import '../fs_ffi.dart';
import '../trash_ffi.dart';
import '../trash_service.dart';
import 'fs_worker_utils.dart';

final int _deleteConcurrency = Platform.numberOfProcessors.clamp(2, 4);

void deleteWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  final allPaths = <String>[];
  final allPathSet = <String>{};
  final pathTypes = <String, FileSystemEntityType>{};
  int totalFiles = 0;
  List<TaskError> errors = [];
  int processedFiles = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;

  void maybeReport(String currentFile) {
    if (reportClock.elapsedMilliseconds - lastReportMs >=
        progressReportIntervalMs) {
      mainSendPort.send(
        ProgressMessage(
          processedFiles: processedFiles,
          processedBytes: 0,
          currentFile: currentFile,
        ),
      );
      lastReportMs = reportClock.elapsedMilliseconds;
    }
  }

  void addDeletePath(String path, FileSystemEntityType type) {
    if (!allPathSet.add(path)) return;
    allPaths.add(path);
    pathTypes[path] = type;
    totalFiles++;
  }

  void scanForDelete(List<String> sources) {
    for (final src in sources) {
      final type = FileSystemEntity.typeSync(src, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        errors.add(TaskError(path: src, message: t.errors.notFound));
        mainSendPort.send(ErrorMessage(path: src, message: t.errors.notFound));
      } else if (type == FileSystemEntityType.directory) {
        final native = FsFfi.enumerate(src, postorder: false);
        if (native == null) {
          errors.add(
            TaskError(
              path: src,
              message: friendlyFsError(
                FileSystemException(t.errors.directoryNotReadable, src),
              ),
            ),
          );
          mainSendPort.send(
            ErrorMessage(path: src, message: t.errors.notFound),
          );
          continue;
        }
        for (final e in FileEntryCodec.decode(native)) {
          addDeletePath(
            e.path,
            e.type == FileItemType.folder
                ? FileSystemEntityType.directory
                : FileSystemEntityType.file,
          );
        }
        addDeletePath(src, FileSystemEntityType.directory);
      } else {
        addDeletePath(src, type);
      }
    }
  }

  Future<void> executeDelete() async {
    final byDepth = <int, List<String>>{};
    for (final path in allPaths) {
      (byDepth[p.split(path).length] ??= <String>[]).add(path);
    }
    final depths = byDepth.keys.toList()..sort((a, b) => b.compareTo(a));

    Future<void> deletePath(String path) async {
      try {
        await withTransientRetry(() async {
          final type = pathTypes[path];
          if (type == FileSystemEntityType.link) {
            try {
              await Link(path).delete();
            } on FileSystemException {
              await Directory(path).delete(recursive: false);
            }
          } else if (type == FileSystemEntityType.directory) {
            await Directory(path).delete(recursive: false);
          } else if (type == FileSystemEntityType.file) {
            await File(path).delete();
          }
        });
      } catch (e) {
        errors.add(TaskError(path: path, message: friendlyFsError(e)));
      }

      processedFiles++;
      maybeReport(path.split(Platform.pathSeparator).last);
    }

    for (final depth in depths) {
      if (cancelled) break;
      final paths = byDepth[depth]!;
      var next = 0;

      Future<void> run() async {
        while (!cancelled && next < paths.length) {
          final path = paths[next++];
          await deletePath(path);
        }
      }

      await Future.wait([
        for (var i = 0; i < _deleteConcurrency && i < paths.length; i++) run(),
      ]);
    }

    mainSendPort.send(TaskDoneMessage(cancelled: cancelled, errors: errors));
    workerReceivePort.close();
  }

  workerReceivePort.listen((msg) {
    try {
      if (msg is StartCommand) {
        scanForDelete(msg.sources);
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: totalFiles,
            totalBytes: null,
            allPaths: allPaths,
            conflicts: [],
          ),
        );
      } else if (msg is ExecuteCommand) {
        executeDelete().catchError((e, st) {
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
      } else if (msg is CancelCommand) {
        cancelled = true;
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

void trashWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  List<String> sources = const [];
  final errors = <TaskError>[];
  int processedFiles = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;

  void maybeReport(String currentFile) {
    if (reportClock.elapsedMilliseconds - lastReportMs >=
        progressReportIntervalMs) {
      mainSendPort.send(
        ProgressMessage(
          processedFiles: processedFiles,
          processedBytes: 0,
          currentFile: currentFile,
        ),
      );
      lastReportMs = reportClock.elapsedMilliseconds;
    }
  }

  Future<void> executeTrash() async {
    final service = TrashService.instance;
    if (!cancelled) {
      try {
        final failures = await service.trashAll(sources);
        for (final failure in failures) {
          final message = friendlyFsError(
            FileSystemException(failure.message, failure.path),
          );
          errors.add(TaskError(path: failure.path, message: message));
          mainSendPort.send(ErrorMessage(path: failure.path, message: message));
        }
      } catch (e) {
        for (final src in sources) {
          final message = friendlyFsError(e);
          errors.add(TaskError(path: src, message: message));
          mainSendPort.send(ErrorMessage(path: src, message: message));
        }
      }
      processedFiles = sources.length;
      maybeReport('');
    }
    mainSendPort.send(TaskDoneMessage(cancelled: cancelled, errors: errors));
    workerReceivePort.close();
  }

  workerReceivePort.listen((msg) {
    try {
      if (msg is StartCommand) {
        sources = msg.sources;
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: sources.length,
            totalBytes: null,
            allPaths: sources,
            conflicts: const [],
          ),
        );
      } else if (msg is ExecuteCommand) {
        executeTrash().catchError((e, st) {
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
      } else if (msg is CancelCommand) {
        cancelled = true;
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

void trashEntryWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  var type = TaskType.trashDelete;
  var entries = const <TrashEntry>[];
  var cancelled = false;
  final errors = <TaskError>[];
  var processedFiles = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;

  void maybeReport(String currentFile) {
    if (reportClock.elapsedMilliseconds - lastReportMs >=
        progressReportIntervalMs) {
      mainSendPort.send(
        ProgressMessage(
          processedFiles: processedFiles,
          processedBytes: 0,
          currentFile: currentFile,
        ),
      );
      lastReportMs = reportClock.elapsedMilliseconds;
    }
  }

  Future<void> executeTrashEntries() async {
    if (PlatformPaths.isWindows && !cancelled) {
      final nativeEntries = entries
          .where((entry) => entry.nativeId != null)
          .toList();
      final ids = [for (final entry in nativeEntries) entry.nativeId!];
      final failures = type == TaskType.trashRestore
          ? TrashFfi.restore(ids)
          : TrashFfi.purge(ids);
      final entriesById = {
        for (final entry in nativeEntries) entry.nativeId!: entry,
      };
      for (final failure in failures) {
        final entry = entriesById[failure.path];
        final path = entry?.virtualPath ?? kTrashPath;
        final message = friendlyFsError(
          FileSystemException(failure.message, path),
        );
        errors.add(TaskError(path: path, message: message));
        mainSendPort.send(ErrorMessage(path: path, message: message));
      }
      processedFiles = nativeEntries.length;
      maybeReport('');
    } else {
      final repo = TrashRepository.instance;
      for (final entry in entries) {
        if (cancelled) break;
        try {
          if (type == TaskType.trashRestore) {
            await repo.restore(entry);
          } else {
            await repo.deletePermanently(entry);
          }
        } catch (e) {
          final message = friendlyFsError(e);
          errors.add(TaskError(path: entry.virtualPath, message: message));
          mainSendPort.send(
            ErrorMessage(path: entry.virtualPath, message: message),
          );
        }
        processedFiles++;
        maybeReport(entry.displayName);
        if (processedFiles % 4 == 0) {
          await Future.delayed(Duration.zero);
        }
      }
    }

    mainSendPort.send(TaskDoneMessage(cancelled: cancelled, errors: errors));
    workerReceivePort.close();
  }

  workerReceivePort.listen((msg) {
    try {
      if (msg is StartCommand) {
        type = msg.type;
        entries = _decodeTrashEntries(msg.options['entries'] ?? '[]');
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: entries.length,
            totalBytes: null,
            allPaths: [for (final e in entries) e.virtualPath],
            conflicts: const [],
          ),
        );
      } else if (msg is ExecuteCommand) {
        executeTrashEntries().catchError((e, st) {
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
      } else if (msg is CancelCommand) {
        cancelled = true;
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

List<TrashEntry> _decodeTrashEntries(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List) return const [];

  return [
    for (final item in decoded)
      if (item is Map)
        TrashEntry(
          virtualPath: item['virtualPath'] as String? ?? '',
          displayName: item['displayName'] as String? ?? '',
          realDataPath: item['realDataPath'] as String? ?? '',
          originalPath: item['originalPath'] as String?,
          deletedAt: DateTime.fromMillisecondsSinceEpoch(
            item['deletedAt'] as int? ?? 0,
          ),
          size: item['size'] as int? ?? 0,
          isDirectory: item['isDirectory'] as bool? ?? false,
          infoPath: item['infoPath'] as String?,
          nativeId: item['nativeId'] as String?,
        ),
  ];
}
