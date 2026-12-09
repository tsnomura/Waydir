import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/features/quick_look/generators/input_processes.dart';
import 'package:waydir/utils/process_tree.dart';

Future<Process> _holdOpen(String path) {
  if (Platform.isWindows) {
    return Process.start('cmd', [
      '/c',
      'powershell',
      '-NoProfile',
      '-Command',
      "\$f = [IO.File]::Open('$path', 'Open', 'Read', 'Read'); "
          "Write-Output ready; Start-Sleep 30",
    ]);
  }

  return Process.start('sh', [
    '-c',
    'exec 3<"\$0"; echo ready; sleep 30',
    path,
  ]);
}

Future<void> _ready(Process process) => process.stdout.firstWhere(
  (chunk) => String.fromCharCodes(chunk).contains('ready'),
);

void main() {
  late Directory root;
  late File file;

  setUp(() {
    root = Directory.systemTemp.createTempSync('input_processes_test');
    file = File(p.join(root.path, 'clip.mp4'))..writeAsStringSync('x');
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('release kills readers started through a launcher', () async {
    final process = await _holdOpen(file.path);
    final tracked = InputProcesses.track(file.path, process, killProcessTree);
    await _ready(process);
    if (Platform.isWindows) {
      expect(file.deleteSync, throwsA(isA<FileSystemException>()));
    }

    await InputProcesses.release([
      file.path,
    ]).timeout(const Duration(seconds: 10));

    expect(tracked.released, isTrue);
    expect(InputProcesses.isHeld(file.path), isTrue);
    file.deleteSync();
    expect(file.existsSync(), isFalse);

    InputProcesses.unhold([file.path]);
    expect(InputProcesses.isHeld(file.path), isFalse);
  });

  test('holds nest and match paths case-insensitively on Windows', () async {
    await InputProcesses.release([file.path]);
    await InputProcesses.release([file.path]);
    InputProcesses.unhold([file.path]);
    expect(InputProcesses.isHeld(file.path), isTrue);
    if (Platform.isWindows) {
      expect(InputProcesses.isHeld(file.path.toUpperCase()), isTrue);
    }

    InputProcesses.unhold([file.path]);
    expect(InputProcesses.isHeld(file.path), isFalse);
  });

  test('a release with nothing running completes at once', () async {
    await InputProcesses.release([
      file.path,
    ]).timeout(const Duration(seconds: 1));
    InputProcesses.unhold([file.path]);
    expect(InputProcesses.isHeld(file.path), isFalse);
  });
}
