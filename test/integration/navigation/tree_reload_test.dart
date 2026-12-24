@Tags(<String>['integration'])
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/core/settings/settings_store.dart';
import 'package:waydir/features/navigation/navigation_store.dart';
import 'package:waydir/features/operations/operation_store.dart';

void main() {
  late Directory tmpDir;
  late OperationStore operationStore;
  late NavigationStore store;
  late String previousMode;

  setUpAll(() async {
    await SettingsStore.instance.load(executor: NativeDatabase.memory());
  });

  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    for (var i = 0; i < 100; i++) {
      if (!store.isLoading.value && store.treeLoadingPaths.value.isEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  List<String> names() => [for (final f in store.navigableFiles) f.name];

  setUp(() async {
    previousMode = SettingsStore.instance.fileViewMode.value;
    tmpDir = Directory.systemTemp.createTempSync('waydir_tree_reload_');
    Directory(p.join(tmpDir.path, 'a', 'a1')).createSync(recursive: true);
    Directory(p.join(tmpDir.path, 'b')).createSync(recursive: true);
    File(p.join(tmpDir.path, 'a', 'old_a.txt')).writeAsStringSync('x');
    File(p.join(tmpDir.path, 'a', 'a1', 'old_a1.txt')).writeAsStringSync('x');
    File(p.join(tmpDir.path, 'b', 'old_b.txt')).writeAsStringSync('x');
    File(p.join(tmpDir.path, 'top.txt')).writeAsStringSync('y');
    operationStore = OperationStore();
    store = NavigationStore(
      operationStore: operationStore,
      initialPath: tmpDir.path,
    );
    await settle();
    SettingsStore.instance.fileViewMode.value = 'tree';
  });

  tearDown(() {
    SettingsStore.instance.fileViewMode.value = previousMode;
    store.dispose();
    operationStore.dispose();
    if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
  });

  test('reload refreshes open nested branches and keeps expansion', () async {
    store.expandTreeLevel();
    await settle();
    final a1 = store.navigableFiles.firstWhere((f) => f.name == 'a1');
    store.toggleTreeFolder(a1);
    await settle();
    expect(names(), [
      'a',
      'a1',
      'old_a1.txt',
      'old_a.txt',
      'b',
      'old_b.txt',
      'top.txt',
    ]);

    File(p.join(tmpDir.path, 'a', 'old_a.txt')).deleteSync();
    File(p.join(tmpDir.path, 'a', 'new_a.txt')).writeAsStringSync('x');
    File(p.join(tmpDir.path, 'a', 'a1', 'old_a1.txt')).deleteSync();
    File(p.join(tmpDir.path, 'a', 'a1', 'new_a1.txt')).writeAsStringSync('x');
    File(p.join(tmpDir.path, 'b', 'new_b.txt')).writeAsStringSync('x');

    await store.reload();
    await settle();

    expect(names(), [
      'a',
      'a1',
      'new_a1.txt',
      'new_a.txt',
      'b',
      'new_b.txt',
      'old_b.txt',
      'top.txt',
    ]);
    expect(
      store.treeExpandedPaths.value,
      containsAll([
        p.join(tmpDir.path, 'a'),
        p.join(tmpDir.path, 'a', 'a1'),
        p.join(tmpDir.path, 'b'),
      ]),
    );
  });

  test('reload drops deleted expanded branches from tree children', () async {
    final aPath = p.join(tmpDir.path, 'a');
    final a1Path = p.join(aPath, 'a1');
    store.expandTreeLevel();
    await settle();
    final a1 = store.navigableFiles.firstWhere((f) => f.name == 'a1');
    store.toggleTreeFolder(a1);
    await settle();
    expect(store.treeChildren.value.containsKey(a1Path), isTrue);

    Directory(a1Path).deleteSync(recursive: true);

    await store.reload();
    await settle();

    expect(names(), isNot(contains('a1')));
    expect(names(), isNot(contains('old_a1.txt')));
    expect(store.treeChildren.value.containsKey(a1Path), isFalse);
  });

  test('reload clears cached children of collapsed branches', () async {
    final a = store.navigableFiles.firstWhere((f) => f.name == 'a');
    store.toggleTreeFolder(a);
    await settle();
    store.toggleTreeFolder(a);
    await settle();

    File(p.join(tmpDir.path, 'a', 'fresh.txt')).writeAsStringSync('x');
    await store.reload();
    await settle();

    store.toggleTreeFolder(a);
    await settle();
    expect(names(), contains('fresh.txt'));
  });

  test(
    'reload outside tree view clears stale cached children for later tree view',
    () async {
      final a = store.navigableFiles.firstWhere((f) => f.name == 'a');
      store.toggleTreeFolder(a);
      await settle();

      SettingsStore.instance.fileViewMode.value = 'list';
      File(p.join(tmpDir.path, 'a', 'from_list.txt')).writeAsStringSync('x');
      await store.reload();
      await settle();

      SettingsStore.instance.fileViewMode.value = 'tree';
      await settle();
      expect(names(), contains('from_list.txt'));
    },
  );
}
