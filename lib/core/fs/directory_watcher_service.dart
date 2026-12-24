import 'dart:async';
import 'dart:io';

import '../logging/app_logger.dart';
import 'file_system_service.dart';

/// Coalesced directory-change notifier.
///
/// Dart's [Directory.watch] already wraps the native backend (inotify on
/// Linux, FSEvents on macOS, ReadDirectoryChangesW on Windows). On top of
/// that this service batches a burst of events into a single callback and,
/// crucially, reports *which* child paths changed so the caller can apply an
/// incremental patch instead of re-scanning the whole directory.
///
/// [fullReload] is set when a precise patch is unsafe: move/rename events
/// (the old↔new pairing is ambiguous), watcher errors, or a storm large
/// enough that per-path stats would cost as much as a full relist.
typedef DirectoryChangeCallback =
    void Function(Set<String> changedPaths, bool fullReload);

class DirectoryWatcherService {
  static const _debounce = Duration(milliseconds: 100);
  static const _stormThreshold = 64;
  static const _restartDelay = Duration(milliseconds: 500);

  StreamSubscription<FileSystemEvent>? _subscription;
  Timer? _debounceTimer;
  Timer? _restartTimer;
  String? _watchedPath;
  DirectoryChangeCallback? _onChange;

  final Set<String> _pending = {};
  bool _fullReload = false;

  bool get isWatching => _subscription != null;

  bool get hasPending => _pending.isNotEmpty || _fullReload;

  bool watch(String path, DirectoryChangeCallback onChange) {
    if (_watchedPath == path && _subscription != null) {
      _onChange = onChange;

      return false;
    }
    stop();
    _watchedPath = path;
    _onChange = onChange;
    _subscribe(path);

    return true;
  }

  void _lost(String path) {
    if (_watchedPath != path) return;
    _subscription?.cancel();
    _subscription = null;
    _scheduleRestart(path);
  }

  void _scheduleRestart(String path) {
    _restartTimer?.cancel();
    _restartTimer = Timer(_restartDelay, () => _resubscribeIfPresent(path));
  }

  Future<void> _resubscribeIfPresent(String path) async {
    if (_watchedPath != path) return;
    final exists = await FileSystemService.directoryExists(
      path,
    ).catchError((Object _) => false);
    if (_watchedPath != path || _subscription != null) return;
    if (!exists) {
      _scheduleRestart(path);

      return;
    }
    _subscribe(path);
    _fullReload = true;
    _scheduleNotify();
  }

  void _subscribe(String path) {
    try {
      final dir = Directory(path);
      _subscription = dir
          .watch(recursive: false)
          .listen(
            (event) {
              if (_watchedPath != path) return;
              if (event.path == path &&
                  (event is FileSystemDeleteEvent ||
                      event is FileSystemMoveEvent)) {
                _lost(path);

                return;
              }
              _accumulate(event);
              _scheduleNotify();
            },
            onDone: () => _lost(path),
            onError: (e) {
              if (_watchedPath != path) return;
              log.warn(
                'fs.watcher',
                'watch error, full reload + restart',
                error: e,
              );
              _fullReload = true;
              _scheduleNotify();
              _lost(path);
            },
            cancelOnError: true,
          );
    } catch (e, s) {
      log.warn('fs.watcher', 'failed to start watch', error: e, stack: s);
    }
  }

  void _accumulate(FileSystemEvent event) {
    if (event is FileSystemMoveEvent) {
      _fullReload = true;

      return;
    }
    _pending.add(event.path);
    if (_pending.length > _stormThreshold) _fullReload = true;
  }

  void _scheduleNotify() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      final cb = _onChange;
      if (cb == null) return;
      final changed = Set<String>.from(_pending);
      final full = _fullReload || changed.isEmpty;
      _pending.clear();
      _fullReload = false;
      cb(changed, full);
    });
  }

  void stop() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _restartTimer?.cancel();
    _restartTimer = null;
    _subscription?.cancel();
    _subscription = null;
    _watchedPath = null;
    _onChange = null;
    _pending.clear();
    _fullReload = false;
  }

  void dispose() => stop();
}
