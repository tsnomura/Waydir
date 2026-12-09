import 'dart:io';

/// Kills [process] and every process it started, and completes once they
/// have exited. On Windows a command can be a launcher (a scoop shim, a
/// .cmd wrapper) that runs the real program as a child; killing only the
/// launcher leaves the child running with the input file still open.
Future<void> killProcessTree(
  Process process, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  if (Platform.isWindows) {
    try {
      await Process.run('taskkill', [
        '/PID',
        '${process.pid}',
        '/T',
        '/F',
      ]).timeout(timeout);
    } catch (_) {}
  }
  process.kill(ProcessSignal.sigkill);
  await process.exitCode.timeout(timeout, onTimeout: () => -1);
}
