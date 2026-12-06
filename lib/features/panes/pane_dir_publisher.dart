import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/platform/app_dirs.dart';
import '../../core/platform/windows_folder_shortcut.dart';

/// The reverse of `TerminalCwdSignal`: publishes each pane's current
/// directory to a plain-text file, so a shell can `cd` into whatever a pane
/// is showing instead of the other way around.
///
/// Terminals Waydir spawns get `WAYDIR_ORIGIN_PANE` (the pane index, `0` or
/// `1`) in their environment. `$WAYDIR_PANE_DIR_ROOT/$WAYDIR_ORIGIN_PANE.txt`
/// always holds that pane's current directory; `active.txt` always holds
/// whichever pane currently has focus — the file an *external* shell (no
/// `WAYDIR_ORIGIN_PANE` of its own) should read.
///
/// On Linux and macOS, a symlink named `key` next to each `key.txt` points
/// at the same directory, so a file dialog bookmark made once on
/// `pane_dirs/active` keeps following Waydir. On Windows a symlink needs
/// developer mode and a Quick Access pin resolves it to its target, so each
/// key gets a folder shortcut under "This PC" instead ([shortcutNames]),
/// which every Open/Save dialog lists and which also reaches network drives.
///
/// One-time shell setup — falls back to `active.txt` outside Waydir:
///   PowerShell:      `function wcd { $pane = if ($env:WAYDIR_ORIGIN_PANE) { $env:WAYDIR_ORIGIN_PANE } else { 'active' }; Set-Location (Get-Content "$env:WAYDIR_PANE_DIR_ROOT\$pane.txt") }`
///   Git Bash (MSYS): `wcd() { cd "$(cat "$WAYDIR_PANE_DIR_ROOT/${WAYDIR_ORIGIN_PANE:-active}.txt")"; }`
///   bash/zsh (Unix): `wcd() { cd "$(cat "$WAYDIR_PANE_DIR_ROOT/${WAYDIR_ORIGIN_PANE:-active}.txt")"; }`
class PaneDirPublisher {
  PaneDirPublisher._();

  static const shortcutNames = {
    'active': 'Waydir (active pane)',
    '0': 'Waydir (pane 1)',
    '1': 'Waydir (pane 2)',
  };

  @visibleForTesting
  static String? Function() shortcutRoot =
      WindowsFolderShortcut.networkShortcutsDir;

  static final Map<String, String> _lastWritten = {};
  static final Map<String, String> _wantedShortcut = {};
  static final Map<String, Future<void>> _shortcutWork = {};

  static Future<String> directory() async {
    final dir = await AppDirs.support();

    return p.join(dir, 'pane_dirs');
  }

  /// Writes `key.txt` = [path] under [dirRoot], skipping the write if
  /// unchanged since the last call for that key.
  static void publish(String dirRoot, String key, String path) {
    if (_lastWritten[key] == path) return;
    try {
      File(p.join(dirRoot, '$key.txt')).writeAsStringSync(path);
      _lastWritten[key] = path;
    } catch (e, st) {
      log.warn(
        'terminal',
        'failed to publish pane dir for $key',
        error: e,
        stack: st,
      );
    }
    if (Platform.isWindows) {
      _updateShortcut(dirRoot, key, path);
    } else {
      _updateLink(dirRoot, key, path);
    }
  }

  /// Completes once every queued Windows shortcut update has run.
  @visibleForTesting
  static Future<void> idle() => Future.wait(_shortcutWork.values.toList());

  static void _updateLink(String dirRoot, String key, String path) {
    if (!p.isAbsolute(path) || !FileSystemEntity.isDirectorySync(path)) {
      return;
    }
    final link = Link(p.join(dirRoot, key));
    try {
      final tmp = Link(p.join(dirRoot, '.$key.link'));
      if (tmp.existsSync()) tmp.deleteSync();
      tmp.createSync(path);
      tmp.renameSync(link.path);
    } catch (e, st) {
      log.warn(
        'terminal',
        'failed to link pane dir for $key',
        error: e,
        stack: st,
      );
    }
  }

  static void _updateShortcut(String dirRoot, String key, String path) {
    final name = shortcutNames[key];
    final root = shortcutRoot();
    if (name == null || root == null) return;
    _wantedShortcut[key] = path;
    if (_shortcutWork.containsKey(key)) return;
    _shortcutWork[key] = _drainShortcut(dirRoot, key, p.join(root, name));
  }

  static Future<void> _drainShortcut(
    String dirRoot,
    String key,
    String folder,
  ) async {
    String? done;
    try {
      while (_wantedShortcut[key] != done) {
        final path = _wantedShortcut[key]!;
        done = path;
        try {
          await Isolate.run(() => _writeShortcut(dirRoot, key, folder, path));
        } catch (e, st) {
          log.warn(
            'terminal',
            'failed to update the pane dir shortcut for $key',
            error: e,
            stack: st,
          );
        }
      }
    } finally {
      unawaited(_shortcutWork.remove(key));
    }
  }

  static void _writeShortcut(
    String dirRoot,
    String key,
    String folder,
    String path,
  ) {
    final stale = Link(p.join(dirRoot, key));
    if (stale.existsSync()) stale.deleteSync();
    if (!p.isAbsolute(path) || !FileSystemEntity.isDirectorySync(path)) {
      return;
    }
    WindowsFolderShortcut.write(folder, path);
  }
}
