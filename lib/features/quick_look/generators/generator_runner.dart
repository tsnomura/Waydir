import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show Brightness;
import 'package:path/path.dart' as p;

import '../../../core/logging/app_logger.dart';
import '../../../core/models/file_entry.dart';
import '../../../core/platform/app_dirs.dart';
import '../../../ui/theme/app_theme.dart';
import '../../../utils/cancel_token.dart';
import '../../../utils/concurrency_gate.dart';
import 'generator_cache_location.dart';
import 'generator_def.dart';
import 'generator_registry.dart';
import 'input_processes.dart';

/// Runs the generator matching [entry]'s extension, if any, and returns the
/// path to a cached preview image. Returns null when there is no matching
/// generator, or the command failed, timed out, or produced nothing — the
/// caller falls back to the default file icon in every one of those cases.
class GeneratorRunner {
  GeneratorRunner._();

  static const _stderrTailLimit = 4096;

  @visibleForTesting
  static Future<String> Function() cacheDirectory = AppDirs.generatorCache;

  static Future<String> cacheDirectoryFor(FileEntry entry) async =>
      GeneratorCacheLocation.forSource(
        entry.realPath,
        fallback: await cacheDirectory(),
      );

  @visibleForTesting
  static bool Function() darkTheme = () =>
      AppColors.brightness == Brightness.dark;

  /// Renders the body of a Markdown fenced block whose language a generator
  /// claims via `fences`. The body is stored under the cache's `fences/`
  /// folder, named by a hash of its content, and run like any other file.
  static Future<FenceResult> previewFence(
    String language,
    String source,
  ) async {
    final def = GeneratorRegistry.instance.forFence(language);
    if (def == null) return (path: null, error: null);
    final dir = Directory(p.join(await cacheDirectory(), 'fences'));
    await dir.create(recursive: true);
    final hash = sha256
        .convert(utf8.encode('${def.id}|$source'))
        .toString()
        .substring(0, 32);
    final file = File(p.join(dir.path, 'fence-$hash.${def.extensions.first}'));
    if (!await file.exists()) {
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(source, flush: true);
      await tmp.rename(file.path);
    }

    final entry = FileEntry.fromFileSystemEntity(file);
    final path = await _generate(entry, def, 0, def.args, 'preview');

    return (
      path: path,
      error: path == null
          ? _failureMessages[_requestKey(entry, def, 'preview', 0)]
          : null,
    );
  }

  static final _failureMessages = <String, String>{};

  static String _requestKey(
    FileEntry entry,
    GeneratorDef def,
    String variant,
    int position,
  ) => [
    entry.realPath,
    entry.modifiedMs,
    entry.size,
    def.id,
    variant,
    position,
    if (def.usesTheme) def.themeArg(dark: darkTheme()),
  ].join('|');

  static String _failureSummary(String text) {
    final lines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final tail = lines.skip(lines.length > 3 ? lines.length - 3 : 0).join('\n');

    return tail.length > 400 ? tail.substring(tail.length - 400) : tail;
  }

  static void _recordFailure(String key, String message) {
    final summary = _failureSummary(message);
    if (summary.isNotEmpty) _failureMessages[key] = summary;
  }

  // Probes are cheap but not free; memoize a deterministic outcome (success,
  // or a genuine failure) per file+generator for the lifetime of the app so
  // paging back and forth doesn't re-probe. A timed-out probe is NOT stored
  // here — under load (e.g. many grid thumbnails probing at once) a timeout
  // can be transient, so it's left retryable rather than stuck forever.
  static final _probeCache = <String, double?>{};
  static final _probeInFlight = <String, Future<double?>>{};

  /// The number of pages [entry]'s matched generator offers: the fixed
  /// [GeneratorDef.pageCount] for [PagingMode.time], the file's own probed
  /// count for [PagingMode.discrete], or 1 for anything else (including no
  /// matching generator at all).
  static Future<int> resolvePageCount(FileEntry entry) async {
    final def = GeneratorRegistry.instance.forExtension(
      entry.extension,
      GeneratorUse.quickLook,
    );
    if (def == null) return 1;
    if (def.pagingMode != PagingMode.discrete) return def.pageCount;
    final count = await _probeNumber(entry, def);
    if (count == null) return 1;

    return count.round().clamp(1, 100000);
  }

  /// [entry]'s duration in seconds, via the same probe (and cache) used to
  /// place each page's `%SEEK%` — only meaningful when its matched generator
  /// pages by [PagingMode.time]; null otherwise, including when there's no
  /// matching generator at all. Used by Quick Look's audio playback to turn
  /// a page number into an absolute seek position.
  static Future<double?> probeDurationSeconds(FileEntry entry) {
    final def = GeneratorRegistry.instance.forExtension(
      entry.extension,
      GeneratorUse.quickLook,
    );
    if (def == null || def.pagingMode != PagingMode.time) {
      return Future.value(null);
    }

    return _probeNumber(entry, def);
  }

  /// Wipes every cached preview image, for use after a generator is added,
  /// edited or deleted from Preferences — editing fields outside the cache
  /// key (`outputExt`, `timeoutSeconds`, paging/probe fields) wouldn't
  /// otherwise invalidate a stale cached image, and deleting a generator
  /// would otherwise leave its cache entries as permanent orphans.
  static Future<void> clearCache() async {
    _failedKeys.clear();
    _failureMessages.clear();
    _probeCache.clear();
    final fallback = await cacheDirectory();
    final dirs = [
      fallback,
      ...await GeneratorCacheLocation.existingDirectories(fallback: fallback),
    ];
    for (final path in dirs) {
      final dir = Directory(path);
      if (!await dir.exists()) continue;
      await for (final entity in dir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
  }

  // Background prefetch and the on-demand fetch for whichever page is
  // currently shown can both ask for the same page at once; memoize
  // in-flight requests so they share one run instead of racing to generate
  // and write the same cache file.
  static final _previewInFlight = SharedJobs<String?>();

  // A page that genuinely failed (bad command/args, no output produced)
  // would otherwise be retried in full every time it's requested again —
  // costly for a grid tile that can scroll in and out of view repeatedly.
  // A timeout is NOT recorded here — it's left retryable, for the same
  // "may just be transient load" reason as _probeCache above. Cleared by
  // clearCache() so fixing a broken generator and reloading allows an
  // immediate retry.
  static final _failedKeys = <String>{};

  static Future<String?> preview(
    FileEntry entry, {
    int position = 0,
    GeneratorUse use = GeneratorUse.quickLook,
    CancelToken? cancel,
  }) {
    final def = GeneratorRegistry.instance.forExtension(entry.extension, use);
    if (def == null) return Future.value(null);

    return _generate(entry, def, position, def.args, 'preview', cancel: cancel);
  }

  /// The image shown as this file's grid thumbnail. Identical to — and
  /// shares the cache of — page 0 of [preview] unless the matched generator
  /// sets `thumbnailArgs`, in which case that command runs instead. Always a
  /// single static image: the grid never pages, regardless of
  /// [GeneratorDef.pagingMode].
  static Future<String?> thumbnail(FileEntry entry, {CancelToken? cancel}) {
    final def = GeneratorRegistry.instance.forExtension(
      entry.extension,
      GeneratorUse.thumbnail,
    );
    if (def == null || def.textOutput) return Future.value(null);
    final custom = def.thumbnailArgs;
    if (custom == null) {
      return _generate(entry, def, 0, def.args, 'preview', cancel: cancel);
    }

    return _generate(entry, def, 0, custom, 'thumbnail', cancel: cancel);
  }

  static Future<String?> _generate(
    FileEntry entry,
    GeneratorDef def,
    int position,
    List<String> args,
    String variant, {
    CancelToken? cancel,
  }) {
    final key = _requestKey(entry, def, variant, position);
    if (_failedKeys.contains(key)) return Future.value(null);

    return _previewInFlight.run(
      key,
      cancel,
      (abort) =>
          _generatePreview(entry, def, position, args, variant, key, abort),
    );
  }

  static Future<String?> _generatePreview(
    FileEntry entry,
    GeneratorDef def,
    int position,
    List<String> args,
    String variant,
    String failureKey,
    CancelToken abort,
  ) async {
    var page = position < 0 ? 0 : position;
    var seek = '00:00:00.000';
    if (def.pagingMode == PagingMode.fixed) {
      page = page.clamp(0, def.pageCount - 1);
    }
    if (def.pagingMode == PagingMode.time) {
      page = page.clamp(0, def.pageCount - 1);
      final duration = await _probeNumber(entry, def);
      if (duration == null) return null;
      // Never seek to the exact end of the file — ffmpeg (and most decoders)
      // can't extract a frame past the last one, so pageCount samples split
      // [0, duration) rather than [0, duration].
      seek = formatSeek(duration * page / def.pageCount);
    }

    final cacheDir = await cacheDirectoryFor(entry);
    final key = _cacheKey(entry, def, args, variant, page);
    final cachePath = p.join(cacheDir, '$key.${def.outputExt}');
    if (await File(cachePath).exists()) return cachePath;
    if (abort.isCancelled) return null;

    // Must keep the real output extension at the end (not appended after
    // it) — tools like ffmpeg infer the output format/muxer from the
    // filename extension, so "*.png.tmp-123" fails while "tmp-123.png"
    // works. Named after the cache key (unique per in-flight generation,
    // guaranteed by _previewInFlight's dedup) rather than a wall-clock
    // timestamp — concurrent generations for different files (now possible
    // since the grid can request many at once) could otherwise land on the
    // same low-resolution timestamp and race to rename each other's output
    // onto the wrong file's cache path.
    final tmpPath = p.join(cacheDir, 'tmp-$key.${def.outputExt}');
    final substitutedArgs = _substitute(
      args,
      entry: entry,
      output: tmpPath,
      cacheDir: cacheDir,
      seek: seek,
      position: page,
      angle: formatAngle(page, def.pageCount),
      theme: def.themeArg(dark: darkTheme()),
    );

    try {
      final result = await _run(
        def.cmd,
        substitutedArgs,
        def.timeout,
        stdoutPath: def.captureStdout ? tmpPath : null,
        abort: abort,
        input: entry.realPath,
      );
      if (result.cancelled) {
        await _tryDelete(tmpPath);

        return null;
      }
      if (result.timedOut) {
        log.warn(
          'quick-look',
          'generator "${def.id}" timed out for ${entry.realPath}: '
              '${result.stderrTail}',
        );
        await _tryDelete(tmpPath);
        _recordFailure(
          failureKey,
          'timed out after ${def.timeout.inSeconds}s\n${result.stderrTail}',
        );

        return null;
      }
      if (result.exitCode != 0) {
        log.warn(
          'quick-look',
          'generator "${def.id}" failed (exit ${result.exitCode}) for '
              '${entry.realPath}: ${result.stderrTail}',
        );
        await _tryDelete(tmpPath);
        _failedKeys.add(failureKey);
        _recordFailure(
          failureKey,
          result.stderrTail.trim().isEmpty
              ? 'exit code ${result.exitCode}'
              : result.stderrTail,
        );

        return null;
      }
      final tmpFile = File(tmpPath);
      if (!await tmpFile.exists() || await tmpFile.length() == 0) {
        await _tryDelete(tmpPath);
        _failedKeys.add(failureKey);
        _recordFailure(failureKey, 'no output');

        return null;
      }
      await tmpFile.rename(cachePath);
      _failureMessages.remove(failureKey);

      return cachePath;
    } catch (error, stack) {
      log.warn(
        'quick-look',
        'generator "${def.id}" errored for ${entry.realPath}',
        error: error,
        stack: stack,
      );
      await _tryDelete(tmpPath);
      _failedKeys.add(failureKey);
      _recordFailure(
        failureKey,
        error is ProcessException
            ? '${error.executable}: ${error.message}'
            : '$error',
      );

      return null;
    }
  }

  /// Runs [def.probeCmd] and returns a duration in seconds ([PagingMode.time])
  /// or a page/unit count ([PagingMode.discrete]) — [def.probePattern]
  /// extracts it from the output when it isn't already a bare number.
  static Future<double?> _probeNumber(FileEntry entry, GeneratorDef def) {
    final key = [
      entry.realPath,
      entry.modifiedMs,
      entry.size,
      def.probeCmd,
      def.probeArgs.join(' '),
      def.probePattern,
    ].join('|');
    if (_probeCache.containsKey(key)) return Future.value(_probeCache[key]);

    return _probeInFlight.putIfAbsent(key, () async {
      try {
        return await _runProbe(entry, def, key);
      } finally {
        _probeInFlight.remove(key);
      }
    });
  }

  static Future<double?> _runProbe(
    FileEntry entry,
    GeneratorDef def,
    String key,
  ) async {
    final args = def.probeArgs
        .map((arg) => arg.replaceAll('%INPUT%', entry.realPath))
        .toList();
    try {
      final result = await _run(
        def.probeCmd!,
        args,
        def.timeout,
        input: entry.realPath,
      );
      if (result.cancelled) return null;
      if (result.timedOut) {
        log.warn(
          'quick-look',
          'generator "${def.id}" probe timed out for ${entry.realPath}: '
              '${result.stderrTail}',
        );

        return null;
      }
      if (result.exitCode != 0) {
        log.warn(
          'quick-look',
          'generator "${def.id}" probe failed (exit ${result.exitCode}) for '
              '${entry.realPath}: ${result.stderrTail}',
        );
        _probeCache[key] = null;

        return null;
      }
      final number = _extractNumber(result.stdout, def.probePattern);
      if (number == null) {
        log.warn(
          'quick-look',
          'generator "${def.id}" probe output didn\'t contain a number for '
              '${entry.realPath}: ${result.stdout}',
        );
      }
      _probeCache[key] = number;

      return number;
    } catch (error, stack) {
      log.warn(
        'quick-look',
        'generator "${def.id}" probe errored for ${entry.realPath}',
        error: error,
        stack: stack,
      );
      _probeCache[key] = null;

      return null;
    }
  }

  static double? _extractNumber(String text, String? pattern) {
    if (pattern == null) return double.tryParse(text.trim());
    final match = RegExp(pattern).firstMatch(text);
    if (match == null) return null;
    final group = match.groupCount >= 1 ? match.group(1) : match.group(0);

    return group == null ? null : double.tryParse(group.trim());
  }

  static List<String> _substitute(
    List<String> args, {
    required FileEntry entry,
    required String output,
    required String cacheDir,
    required String seek,
    required int position,
    required String angle,
    required String theme,
  }) {
    return args
        .map(
          (arg) => arg
              .replaceAll('%INPUT%', entry.realPath)
              .replaceAll('%OUTPUT%', output)
              .replaceAll('%CACHE%', cacheDir)
              .replaceAll('%SEEK%', seek)
              .replaceAll('%POSITION%', position.toString())
              .replaceAll('%PAGE%', (position + 1).toString())
              .replaceAll('%ANGLE%', angle)
              .replaceAll('%THEME%', theme),
        )
        .toList();
  }

  static String formatAngle(int page, int pageCount) {
    if (pageCount <= 1) return '0';
    final degrees = 360 * page / pageCount;
    if (degrees == degrees.roundToDouble()) return degrees.round().toString();

    return degrees.toStringAsFixed(3);
  }

  /// Formats [totalSeconds] as `HH:MM:SS.mmm`, the timestamp form ffmpeg's
  /// (and ffplay's) `-ss` accepts.
  static String formatSeek(double totalSeconds) {
    final ms = (totalSeconds < 0 ? 0 : totalSeconds * 1000).round();
    final h = ms ~/ 3600000;
    final m = (ms % 3600000) ~/ 60000;
    final s = (ms % 60000) ~/ 1000;
    final milli = ms % 1000;
    String two(int v) => v.toString().padLeft(2, '0');

    return '${two(h)}:${two(m)}:${two(s)}.${milli.toString().padLeft(3, '0')}';
  }

  static Future<void> _tryDelete(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  static String _cacheKey(
    FileEntry entry,
    GeneratorDef def,
    List<String> args,
    String variant,
    int page,
  ) {
    final raw = [
      entry.realPath,
      entry.modifiedMs,
      entry.size,
      def.id,
      def.cmd,
      args.join(' '),
      page,
      if (variant == 'thumbnail') variant,
      if (def.usesTheme) def.themeArg(dark: darkTheme()),
    ].join('|');

    return sha256.convert(utf8.encode(raw)).toString();
  }
}

typedef FenceResult = ({String? path, String? error});

class _ProcessResult {
  final int exitCode;
  final bool timedOut;
  final String stdout;
  final String stderrTail;
  final bool cancelled;

  const _ProcessResult(
    this.exitCode,
    this.timedOut,
    this.stdout,
    this.stderrTail, {
    this.cancelled = false,
  });
}

void _killTree(Process process) {
  if (Platform.isWindows) {
    unawaited(
      Process.run('taskkill', [
        '/PID',
        '${process.pid}',
        '/T',
        '/F',
      ]).then((_) {}, onError: (_) {}),
    );
  }
  process.kill();
}

final _processGate = ConcurrencyGate(Platform.numberOfProcessors.clamp(2, 4));

/// Spawns [cmd], draining stdout/stderr as they're produced. Not draining
/// them is not an option: a chatty command (ffmpeg logs per-frame progress
/// to stderr) fills the pipe buffer and blocks the child process forever
/// once nothing is reading it. With [stdoutPath], stdout is written to that
/// file byte for byte instead of being decoded and returned.
Future<_ProcessResult> _run(
  String cmd,
  List<String> args,
  Duration timeout, {
  String? stdoutPath,
  CancelToken? abort,
  String? input,
}) async {
  await _processGate.acquire();
  try {
    if ((abort != null && abort.isCancelled) ||
        (input != null && InputProcesses.isHeld(input))) {
      return const _ProcessResult(-1, false, '', '', cancelled: true);
    }
    final process = await Process.start(cmd, args);
    abort?.onCancel(() => _killTree(process));
    final tracked = input == null
        ? null
        : InputProcesses.track(input, process, _killTree);
    final stdoutBuf = StringBuffer();
    final stderrTail = StringBuffer();
    final Future<void> stdoutDone;
    if (stdoutPath != null) {
      final sink = File(stdoutPath).openWrite();
      stdoutDone = process.stdout.pipe(sink);
    } else {
      stdoutDone = process.stdout
          .transform(const SystemEncoding().decoder)
          .listen(stdoutBuf.write)
          .asFuture<void>();
    }
    process.stderr.transform(const SystemEncoding().decoder).listen((chunk) {
      stderrTail.write(chunk);
      if (stderrTail.length <= GeneratorRunner._stderrTailLimit) return;
      final text = stderrTail.toString();
      stderrTail
        ..clear()
        ..write(text.substring(text.length - GeneratorRunner._stderrTailLimit));
    });
    var timedOut = false;
    final exitCode = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        _killTree(process);

        return -1;
      },
    );
    await stdoutDone.timeout(const Duration(seconds: 5), onTimeout: () {});

    return _ProcessResult(
      exitCode,
      timedOut,
      stdoutBuf.toString(),
      stderrTail.toString(),
      cancelled:
          (abort != null && abort.isCancelled) || (tracked?.released ?? false),
    );
  } finally {
    _processGate.release();
  }
}
