import 'dart:async';
import 'dart:io';

import '../../../core/logging/app_logger.dart';
import '../../../utils/process_tree.dart';
import '../generators/generator_runner.dart';
import 'player_registry.dart';
import 'quick_look_player.dart';

/// Runs the user-configured player command (`player.json`, typically
/// `ffplay`) to actually produce sound. Stays a no-op throughout when no
/// player is configured.
///
/// No shell is involved (same as every other external command Quick Look
/// runs), so there's no wrapping shell process to leave behind — killing the
/// spawned process directly is enough, on every platform.
class FfplayPlayer implements QuickLookPlayer {
  static const _exitTimeout = Duration(seconds: 2);

  Process? _process;
  int _generation = 0;

  @override
  Future<void> play(String path, double startSeconds) async {
    await stop();
    final generation = _generation;
    final config = PlayerRegistry.instance.config;
    if (config == null) return;
    final start = GeneratorRunner.formatSeek(startSeconds);
    final args = config.args
        .map(
          (arg) => arg.replaceAll('%INPUT%', path).replaceAll('%START%', start),
        )
        .toList();
    try {
      final process = await Process.start(config.cmd, args);
      // Drained, not read: nothing downstream needs ffplay's own
      // stdout/stderr, but an unread pipe fills up and blocks the child
      // process forever once the OS buffer is full.
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      if (generation != _generation) {
        await _kill(process);

        return;
      }
      _process = process;
    } catch (error, stack) {
      log.warn(
        'quick-look',
        'player command "${config.cmd}" failed to start for $path',
        error: error,
        stack: stack,
      );
    }
  }

  /// Kills the player and completes once it has exited, so its handle on
  /// the file is closed. A [play] still starting is cancelled too.
  @override
  Future<void> stop() async {
    _generation++;
    final process = _process;
    _process = null;
    if (process == null) return;
    await _kill(process);
  }

  static Future<void> _kill(Process process) =>
      killProcessTree(process, timeout: _exitTimeout);
}
