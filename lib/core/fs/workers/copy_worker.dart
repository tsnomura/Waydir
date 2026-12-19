import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../../../i18n/strings.g.dart';
import '../../models/file_entry.dart';
import '../../models/file_operation.dart';
import '../fs_ffi.dart';
import 'fs_worker_utils.dart';

const int _largeCopyBytes = 16 * 1024 * 1024;

final int _copyConcurrency = () {
  final n = Platform.numberOfProcessors ~/ 2;

  return n.clamp(2, 4);
}();

void copyWorker(List<dynamic> args) {
  final mainSendPort = args.first as SendPort;
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  bool cancelled = false;
  final allPaths = <String>[];
  final fileSizes = <String, int>{};
  final sourceRoots = <String>{};
  int totalBytes = 0;
  int totalFiles = 0;
  final conflicts = <ConflictInfo>[];
  Map<String, ConflictResolution> resolutions = {};
  final runtimeResolutions = <String, ConflictResolution>{};
  final pendingConflicts = <String, ConflictInfo>{};
  final promptedSet = <String>{};
  ConflictResolution? runtimeApplyAll;
  Completer<void>? decisionWaker;
  final errors = <TaskError>[];
  String? destination;
  int processedBytes = 0;
  int processedFiles = 0;
  final reportClock = Stopwatch()..start();
  var lastReportMs = 0;
  var isDuplicate = false;
  final duplicateRootDest = <String, String>{};

  String rootTargetPath(String src, String dest) {
    final name = src.split(Platform.pathSeparator).last;
    final base = '$dest${Platform.pathSeparator}$name';
    if (!isDuplicate) return base;

    return duplicateRootDest[src] ??= uniqueSiblingName(base);
  }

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

  String mapDestination(String srcPath, String dest) {
    final sep = Platform.pathSeparator;
    final srcRoot = findSourceRoot(srcPath, sourceRoots);
    if (srcRoot != null) {
      final relative = srcPath.substring(srcRoot.length);
      if (isDuplicate && duplicateRootDest[srcRoot] != null) {
        return '${duplicateRootDest[srcRoot]}$relative';
      }
      final srcName = srcRoot.split(sep).last;

      return '$dest$sep$srcName$relative';
    }
    final name = srcPath.split(sep).last;

    return '$dest$sep$name';
  }

  Future<void> scanEntity(String src, String dest) async {
    final name = src.split(Platform.pathSeparator).last;
    final targetPath = rootTargetPath(src, dest);

    final type = FileSystemEntity.typeSync(src);
    if (type == FileSystemEntityType.notFound) {
      errors.add(TaskError(path: src, message: t.errors.notFound));
      mainSendPort.send(ErrorMessage(path: src, message: t.errors.notFound));

      return;
    }
    if (type == FileSystemEntityType.directory) {
      allPaths.add(src);
      totalFiles++;
      final native = FsFfi.enumerate(src, postorder: false, withStat: true);
      if (native == null) {
        final message = friendlyFsError(
          FileSystemException(t.errors.directoryNotReadable, src),
        );
        errors.add(TaskError(path: src, message: message));
        mainSendPort.send(ErrorMessage(path: src, message: message));

        return;
      }
      Map<String, FileEntry>? destEntries;
      if (Directory(targetPath).existsSync()) {
        final destNative = FsFfi.enumerate(
          targetPath,
          postorder: false,
          withStat: true,
        );
        if (destNative != null) {
          destEntries = {
            for (final d in FileEntryCodec.decode(destNative)) d.path: d,
          };
        }
      }
      for (final e in FileEntryCodec.decode(native)) {
        allPaths.add(e.path);
        totalFiles++;
        if (e.type != FileItemType.file) continue;
        fileSizes[e.path] = e.size;
        totalBytes += e.size;
        final entryDest = mapDestination(e.path, dest);
        final destEntry = destEntries?[entryDest];
        if (destEntry != null && destEntry.type == FileItemType.file) {
          conflicts.add(
            ConflictInfo(
              sourcePath: e.path,
              targetPath: entryDest,
              name: e.name,
              sourceSize: e.size,
              targetSize: destEntry.size,
              sourceModified: e.modified,
              targetModified: destEntry.modified,
            ),
          );
        }
      }
    } else {
      try {
        final sourceStat = FileStat.statSync(src);
        final size = sourceStat.size;
        allPaths.add(src);
        fileSizes[src] = size;
        totalFiles++;
        totalBytes += size;
        final targetStat = FileStat.statSync(targetPath);
        if (targetStat.type != FileSystemEntityType.notFound) {
          conflicts.add(
            ConflictInfo(
              sourcePath: src,
              targetPath: targetPath,
              name: name,
              sourceSize: size,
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

  Future<bool> processCopyItem(
    String srcPath, {
    bool useAsyncIo = false,
  }) async {
    var resolution =
        runtimeApplyAll ?? runtimeResolutions[srcPath] ?? resolutions[srcPath];
    if (resolution == ConflictResolution.skip) {
      return true;
    }

    var dstPath = mapDestination(srcPath, destination!);
    if (resolution == ConflictResolution.rename) {
      dstPath = uniqueSiblingName(dstPath);
    }

    try {
      final rawType = FileSystemEntity.typeSync(srcPath, followLinks: false);
      final isReparsePoint = rawType == FileSystemEntityType.link;
      final type = isReparsePoint
          ? FileSystemEntity.typeSync(srcPath, followLinks: true)
          : rawType;
      if (type == FileSystemEntityType.notFound) {
        errors.add(TaskError(path: srcPath, message: t.errors.notFound));

        return true;
      } else if (type == FileSystemEntityType.file) {
        final targetExists =
            FileSystemEntity.typeSync(dstPath) != FileSystemEntityType.notFound;
        if (resolution != ConflictResolution.overwrite && targetExists) {
          final size = File(srcPath).lengthSync();
          final targetStat = FileStat.statSync(dstPath);
          final sourceStat = FileStat.statSync(srcPath);
          final info = ConflictInfo(
            sourcePath: srcPath,
            targetPath: dstPath,
            name: srcPath.split(Platform.pathSeparator).last,
            sourceSize: size,
            targetSize: targetStat.size,
            sourceModified: sourceStat.modified,
            targetModified: targetStat.modified,
          );
          pendingConflicts[srcPath] = info;
          emitPrompt(info);

          return false;
        }

        final dstDir = dstPath.substring(
          0,
          dstPath.lastIndexOf(Platform.pathSeparator),
        );
        if (!Directory(dstDir).existsSync()) {
          Directory(dstDir).createSync(recursive: true);
        }

        final fileName = srcPath.split(Platform.pathSeparator).last;
        await copyFileWithRetry(
          File(srcPath),
          dstPath,
          onProgress: (n) {
            processedBytes += n;
            maybeReport(fileName);
          },
          isCancelled: () => cancelled,
          useAsyncIo: isReparsePoint ? false : useAsyncIo,
        );
      } else if (type == FileSystemEntityType.directory) {
        if (!Directory(dstPath).existsSync()) {
          Directory(dstPath).createSync(recursive: true);
        }
      }
    } catch (e) {
      errors.add(TaskError(path: srcPath, message: friendlyFsError(e)));
    }

    return true;
  }

  Future<void> executeCopy() async {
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

    final permits = _copyConcurrency;
    var available = permits;
    final waitQueue = <(int, Completer<void>)>[];

    Future<void> acquire(int weight) {
      if (available >= weight) {
        available -= weight;

        return Future<void>.value();
      }
      final c = Completer<void>();
      waitQueue.add((weight, c));

      return c.future;
    }

    void releasePermit(int weight) {
      available += weight;
      while (waitQueue.isNotEmpty && available >= waitQueue.first.$1) {
        final (w, c) = waitQueue.removeAt(0);
        available -= w;
        c.complete();
      }
    }

    final inFlight = <Future<void>>[];
    for (final srcPath in allPaths) {
      if (cancelled) break;

      if (pendingConflicts.containsKey(srcPath) &&
          runtimeApplyAll == null &&
          runtimeResolutions[srcPath] == null &&
          resolutions[srcPath] == null) {
        continue;
      }

      final effRes =
          runtimeApplyAll ??
          runtimeResolutions[srcPath] ??
          resolutions[srcPath];
      final exclusive =
          (fileSizes[srcPath] ?? 0) >= _largeCopyBytes ||
          effRes == ConflictResolution.rename;
      final weight = exclusive ? permits : 1;
      await acquire(weight);
      if (cancelled) {
        releasePermit(weight);
        break;
      }

      inFlight.add(() async {
        try {
          final handled = await processCopyItem(
            srcPath,
            useAsyncIo: !exclusive,
          );
          if (handled) {
            pendingConflicts.remove(srcPath);
            processedFiles++;
            maybeReport(srcPath.split(Platform.pathSeparator).last);
          }
        } finally {
          releasePermit(weight);
        }
      }());
    }
    await Future.wait(inFlight);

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
        final handled = await processCopyItem(srcPath);
        if (handled) {
          pendingConflicts.remove(srcPath);
          processedFiles++;
          maybeReport(srcPath.split(Platform.pathSeparator).last);
          if (processedFiles % 4 == 0) {
            await Future.delayed(Duration.zero);
          }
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
        isDuplicate = msg.options['duplicate'] == '1';
        for (final src in msg.sources) {
          if (cancelled) break;
          sourceRoots.add(src);
          await scanEntity(src, destination!);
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
        executeCopy().catchError((e, st) {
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
