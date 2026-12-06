import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/core/platform/windows_folder_shortcut.dart';
import 'package:waydir/features/panes/pane_dir_publisher.dart';

void main() {
  late Directory root;
  late Directory first;
  late Directory second;

  setUp(() {
    root = Directory.systemTemp.createTempSync('pane_dir_publisher_test');
    first = Directory(p.join(root.path, 'first'))..createSync();
    second = Directory(p.join(root.path, 'second'))..createSync();
  });

  tearDown(() async {
    await PaneDirPublisher.idle();
    if (Platform.isWindows) {
      for (final entity in root.listSync(recursive: true)) {
        if (entity is Directory) {
          Process.runSync('attrib', ['-r', entity.path]);
        }
      }
    }
    root.deleteSync(recursive: true);
  });

  test('publishes the path as text', () async {
    PaneDirPublisher.publish(root.path, 'text-a', first.path);

    expect(
      File(p.join(root.path, 'text-a.txt')).readAsStringSync(),
      first.path,
    );
  });

  group('symlinks', () {
    test('a link follows the published path', () {
      PaneDirPublisher.publish(root.path, 'link-a', first.path);
      final link = Link(p.join(root.path, 'link-a'));
      expect(link.targetSync(), first.path);

      PaneDirPublisher.publish(root.path, 'link-a', second.path);

      expect(link.targetSync(), second.path);
      expect(Link(p.join(root.path, '.link-a.link')).existsSync(), isFalse);
    });

    test('keeps the last link for a path that is not a local directory', () {
      PaneDirPublisher.publish(root.path, 'link-b', first.path);
      PaneDirPublisher.publish(root.path, 'link-b', 'sftp://host/srv/data');

      expect(
        File(p.join(root.path, 'link-b.txt')).readAsStringSync(),
        'sftp://host/srv/data',
      );
      expect(Link(p.join(root.path, 'link-b')).targetSync(), first.path);
    });
  }, skip: Platform.isWindows);

  group('Windows folder shortcuts', () {
    late Directory shortcuts;

    setUp(() {
      shortcuts = Directory(p.join(root.path, 'shortcuts'))..createSync();
      PaneDirPublisher.shortcutRoot = () => shortcuts.path;
    });

    tearDown(() {
      PaneDirPublisher.shortcutRoot = WindowsFolderShortcut.networkShortcutsDir;
    });

    String shortcut(String key) =>
        p.join(shortcuts.path, PaneDirPublisher.shortcutNames[key]!);

    test('a shortcut follows the published path', () async {
      PaneDirPublisher.publish(root.path, '0', first.path);
      await PaneDirPublisher.idle();

      final folder = shortcut('0');
      expect(WindowsFolderShortcut.target(folder), first.path);
      expect(
        File(p.join(folder, 'desktop.ini')).readAsStringSync(),
        contains('CLSID2={0AFACED1-E828-11D1-9187-B532F1E9575D}'),
      );

      PaneDirPublisher.publish(root.path, '0', second.path);
      await PaneDirPublisher.idle();

      expect(WindowsFolderShortcut.target(folder), second.path);
    });

    test('rapid moves end on the last path', () async {
      for (final dir in [first, second, first, second]) {
        PaneDirPublisher.publish(root.path, '1', dir.path);
      }
      await PaneDirPublisher.idle();

      expect(WindowsFolderShortcut.target(shortcut('1')), second.path);
    });

    test('keeps the last target for a path that is not a directory', () async {
      PaneDirPublisher.publish(root.path, 'active', first.path);
      PaneDirPublisher.publish(root.path, 'active', 'sftp://host/srv/data');
      await PaneDirPublisher.idle();

      expect(WindowsFolderShortcut.target(shortcut('active')), first.path);
    });

    test('removes a symlink left from earlier builds', () async {
      final stale = Link(p.join(root.path, 'active'));
      try {
        stale.createSync(first.path);
      } on FileSystemException {
        markTestSkipped('symlinks need developer mode');

        return;
      }
      PaneDirPublisher.publish(root.path, 'active', second.path);
      await PaneDirPublisher.idle();

      expect(stale.existsSync(), isFalse);
    });
  }, skip: !Platform.isWindows);
}
