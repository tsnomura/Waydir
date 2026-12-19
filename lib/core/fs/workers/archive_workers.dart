import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../../archive/archive_reader.dart';
import '../../archive/archive_writer.dart';
import '../../models/file_operation.dart';
import 'fs_worker_utils.dart';

void extractWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  List<String> sources = const [];
  String? destination;
  var passwords = const <String, String>{};
  int totalFiles = 0;
  final errors = <TaskError>[];
  int processedFiles = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;
  final conflicts = <ConflictInfo>[];
  final conflictKeys = <String>{};
  Map<String, ConflictResolution> resolutions = {};
  final runtimeResolutions = <String, ConflictResolution>{};
  final promptedSet = <String>{};
  ConflictResolution? runtimeApplyAll;
  Completer<void>? decisionWaker;

  String keyOf(String src, String epath) => '$src\u{0}$epath';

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
          processedBytes: 0,
          currentFile: currentFile,
        ),
      );
      lastReportMs = reportClock.elapsedMilliseconds;
    }
  }

  bool unresolved(String key) =>
      runtimeApplyAll == null &&
      runtimeResolutions[key] == null &&
      resolutions[key] == null;

  Future<void> executeExtract() async {
    for (final c in conflicts) {
      if (promptedSet.add(c.sourcePath) && unresolved(c.sourcePath)) {
        mainSendPort.send(ConflictPromptMessage(conflict: c));
      }
    }
    while (!cancelled && conflictKeys.any(unresolved)) {
      decisionWaker = Completer<void>();
      await decisionWaker!.future;
    }
    if (cancelled) {
      mainSendPort.send(TaskDoneMessage(cancelled: true, errors: errors));
      workerReceivePort.close();

      return;
    }

    final dest = destination!;
    for (final src in sources) {
      if (cancelled) break;
      try {
        ArchiveReader.extractAllResolved(
          src,
          (epath, isDir) {
            final target = '$dest/$epath';
            if (isDir) return target;
            final key = keyOf(src, epath);
            if (!conflictKeys.contains(key)) return target;
            final res =
                runtimeApplyAll ??
                runtimeResolutions[key] ??
                resolutions[key] ??
                ConflictResolution.overwrite;

            return switch (res) {
              ConflictResolution.skip => null,
              ConflictResolution.rename => uniqueSiblingName(target),
              ConflictResolution.overwrite => target,
            };
          },
          isCancelled: () => cancelled,
          onEntry: (name) {
            processedFiles++;
            maybeReport(name.split('/').last);
          },
          password: passwords[src],
        );
      } catch (e) {
        errors.add(TaskError(path: src, message: friendlyFsError(e)));
        mainSendPort.send(ErrorMessage(path: src, message: friendlyFsError(e)));
      }
      await Future.delayed(Duration.zero);
    }
    mainSendPort.send(TaskDoneMessage(cancelled: cancelled, errors: errors));
    workerReceivePort.close();
  }

  workerReceivePort.listen((msg) {
    try {
      if (msg is StartCommand) {
        sources = msg.sources;
        destination = msg.destination;
        final encodedPasswords = msg.options['archivePasswords'];
        if (encodedPasswords != null) {
          passwords = (jsonDecode(encodedPasswords) as Map)
              .cast<String, String>();
        }
        final dest = destination!;
        for (final src in sources) {
          try {
            final entries = ArchiveReader.listEntries(src);
            totalFiles += entries.length;
            for (final e in entries) {
              if (e.isDir) continue;
              final target = '$dest/${e.path}';
              final stat = FileStat.statSync(target);
              if (stat.type == FileSystemEntityType.notFound) continue;
              final key = keyOf(src, e.path);
              conflictKeys.add(key);
              conflicts.add(
                ConflictInfo(
                  sourcePath: key,
                  targetPath: target,
                  name: e.path.split('/').last,
                  sourceSize: e.size,
                  targetSize: stat.size,
                  sourceModified: e.mtimeSeconds > 0
                      ? DateTime.fromMillisecondsSinceEpoch(
                          e.mtimeSeconds * 1000,
                        )
                      : stat.modified,
                  targetModified: stat.modified,
                ),
              );
            }
          } catch (e) {
            final msg = friendlyFsError(e);
            errors.add(TaskError(path: src, message: msg));
            mainSendPort.send(ErrorMessage(path: src, message: msg));
          }
        }
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: totalFiles,
            totalBytes: null,
            allPaths: sources,
            conflicts: conflicts,
          ),
        );
      } else if (msg is ExecuteCommand) {
        resolutions = {...resolutions, ...msg.resolutions};
        executeExtract().catchError((e, st) {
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

void compressWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  List<String> sources = const [];
  String? destination;
  var format = ArchiveFormat.zip;
  var level = CompressionLevel.normal;
  String? password;
  int totalFiles = 0;
  int totalBytes = 0;
  final errors = <TaskError>[];
  int processedFiles = 0;
  int processedBytes = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;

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

  Future<void> executeCompress() async {
    try {
      ArchiveWriter.create(
        sources,
        destination!,
        format,
        level,
        password: password,
        isCancelled: () => cancelled,
        onEntry: (name) {
          processedFiles++;
          maybeReport(name.split('/').last);
        },
        onPhase: (label) {
          mainSendPort.send(
            ProgressMessage(
              processedFiles: processedFiles,
              processedBytes: processedBytes,
              currentFile: label,
            ),
          );
        },
        onBytes: (name, bytes) {
          processedBytes += bytes;
          maybeReport(name.split('/').last);
        },
      );
    } catch (e) {
      final message = friendlyFsError(e);
      errors.add(TaskError(path: destination ?? '', message: message));
      mainSendPort.send(
        ErrorMessage(path: destination ?? '', message: message),
      );
    }
    if (cancelled || errors.isNotEmpty) {
      try {
        final f = File(destination!);
        if (f.existsSync()) f.deleteSync();
      } catch (e) {
        final msg = friendlyFsError(e);
        errors.add(TaskError(path: destination ?? '', message: msg));
        mainSendPort.send(ErrorMessage(path: destination ?? '', message: msg));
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

  workerReceivePort.listen((msg) {
    try {
      if (msg is StartCommand) {
        sources = msg.sources;
        destination = msg.destination;
        format = ArchiveFormat.values.byName(msg.options['format'] ?? 'zip');
        level = CompressionLevel.values.byName(
          msg.options['level'] ?? 'normal',
        );
        password = msg.options['password'];
        totalFiles = ArchiveWriter.planCount(sources);
        totalBytes = ArchiveWriter.planWorkBytes(sources, format);
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: totalFiles,
            totalBytes: totalBytes,
            allPaths: sources,
            conflicts: const [],
          ),
        );
      } else if (msg is ExecuteCommand) {
        executeCompress().catchError((e, st) {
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

void archiveEditWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  List<String> addSources = const [];
  String archivePath = '';
  String addInner = '';
  List<String> deleteInner = const [];
  String? renameFrom;
  String? renameTo;
  int totalFiles = 0;
  final errors = <TaskError>[];
  int processedFiles = 0;
  int processedBytes = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;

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

  Future<void> executeEdit() async {
    try {
      ArchiveWriter.mutate(
        archivePath,
        addSources: addSources,
        addInner: addInner,
        deleteInner: deleteInner,
        renameFromInner: renameFrom,
        renameToName: renameTo,
        isCancelled: () => cancelled,
        onEntry: (name) {
          processedFiles++;
          maybeReport(name.split('/').last);
        },
        onPhase: (label) {
          mainSendPort.send(
            ProgressMessage(
              processedFiles: processedFiles,
              processedBytes: processedBytes,
              currentFile: label,
            ),
          );
        },
        onBytes: (name, bytes) {
          processedBytes += bytes;
          maybeReport(name.split('/').last);
        },
      );
    } catch (e) {
      final message = friendlyFsError(e);
      errors.add(TaskError(path: archivePath, message: message));
      mainSendPort.send(ErrorMessage(path: archivePath, message: message));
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

  workerReceivePort.listen((msg) {
    try {
      if (msg is StartCommand) {
        addSources = msg.sources;
        archivePath = msg.options['archive'] ?? '';
        addInner = msg.options['addInner'] ?? '';
        final del = msg.options['deleteInner'] ?? '';
        deleteInner = del.isEmpty ? const [] : del.split('\n');
        renameFrom = msg.options['renameFrom'];
        renameTo = msg.options['renameTo'];
        totalFiles = ArchiveWriter.editPlanCount(archivePath, addSources);
        mainSendPort.send(
          PreScanResultMessage(
            totalFiles: totalFiles,
            totalBytes: null,
            allPaths: addSources,
            conflicts: const [],
          ),
        );
      } else if (msg is ExecuteCommand) {
        executeEdit().catchError((e, st) {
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
