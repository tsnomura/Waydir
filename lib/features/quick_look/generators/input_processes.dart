import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/platform/platform_paths.dart';

/// Generator processes (a page's `ffmpeg`, a duration `ffprobe`, …) by the
/// file they read, so a file operation can stop them and wait until the
/// file is closed before moving or deleting it. Windows refuses to delete a
/// file another process has open, and Quick Look starts several of them on
/// the file under the cursor. While a path is held, no new process starts
/// on it.
class InputProcesses {
  InputProcesses._();

  static final Map<String, Set<InputProcess>> _running = {};
  static final Map<String, int> _holds = {};

  static bool isHeld(String path) => _holds.containsKey(_key(path));

  static InputProcess track(
    String path,
    Process process,
    void Function(Process) kill,
  ) {
    final key = _key(path);
    final tracked = InputProcess._(process, kill);
    (_running[key] ??= {}).add(tracked);
    process.exitCode.whenComplete(() {
      final set = _running[key];
      set?.remove(tracked);
      if (set != null && set.isEmpty) _running.remove(key);
    });

    return tracked;
  }

  /// Holds [paths] until [unhold], kills every process reading them and
  /// completes once those have exited.
  static Future<void> release(Iterable<String> paths) {
    final exits = <Future<int>>[];
    for (final key in paths.map(_key).toSet()) {
      _holds[key] = (_holds[key] ?? 0) + 1;
      for (final tracked in _running[key] ?? const <InputProcess>{}) {
        tracked._release();
        exits.add(tracked.process.exitCode);
      }
    }

    return Future.wait(exits);
  }

  static void unhold(Iterable<String> paths) {
    for (final key in paths.map(_key).toSet()) {
      final count = _holds[key];
      if (count == null) continue;
      if (count <= 1) {
        _holds.remove(key);
      } else {
        _holds[key] = count - 1;
      }
    }
  }

  static String _key(String path) {
    final normalized = p.normalize(path);

    return PlatformPaths.isWindows ? normalized.toLowerCase() : normalized;
  }
}

class InputProcess {
  InputProcess._(this.process, this._kill);

  final Process process;
  final void Function(Process) _kill;
  bool _released = false;

  /// Whether a file operation stopped this process; its result then counts
  /// as cancelled, not as a failure of the generator.
  bool get released => _released;

  void _release() {
    if (_released) return;
    _released = true;
    _kill(process);
  }
}
