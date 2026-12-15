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

  void putCursorOn(String name) => store.cursorIndex.value = store
      .navigableFiles
      .indexWhere((f) => f.name == name);

  setUp(() async {
    previousMode = SettingsStore.instance.fileViewMode.value;
    tmpDir = Directory.systemTemp.createTempSync('waydir_tree_expand_');
    Directory(p.join(tmpDir.path, 'a', 'a1', 'a2')).createSync(recursive: true);
    Directory(p.join(tmpDir.path, 'b', 'b1')).createSync(recursive: true);
    File(p.join(tmpDir.path, 'b', 'b1', 'deep.txt')).writeAsStringSync('x');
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

  test('each call expands one more level until nothing is collapsed', () async {
    expect(store.expandTreeLevel(), isTrue);
    await settle();
    expect(names(), ['a', 'a1', 'b', 'b1', 'top.txt']);

    expect(store.expandTreeLevel(), isTrue);
    await settle();
    expect(names(), ['a', 'a1', 'a2', 'b', 'b1', 'deep.txt', 'top.txt']);

    expect(store.expandTreeLevel(), isTrue);
    await settle();
    expect(store.expandTreeLevel(), isFalse);
  });

  test('evens out the shallowest level first', () async {
    final a = store.navigableFiles.firstWhere((f) => f.name == 'a');
    store.toggleTreeFolder(a);
    await settle();

    store.expandTreeLevel();
    await settle();
    expect(names(), ['a', 'a1', 'b', 'b1', 'top.txt']);
  });

  test('collapse all moves a nested cursor to its top-level folder', () async {
    store.expandTreeLevel();
    await settle();
    store.expandTreeLevel();
    await settle();
    putCursorOn('deep.txt');

    expect(store.collapseTree(), isTrue);
    expect(names(), ['a', 'b', 'top.txt']);
    expect(store.cursorEntry.value?.name, 'b');
    expect(store.collapseTree(), isFalse);
  });

  test('collapse all keeps a top-level cursor', () async {
    store.expandTreeLevel();
    await settle();
    putCursorOn('top.txt');

    store.collapseTree();
    expect(store.cursorEntry.value?.name, 'top.txt');
  });

  test('loads a level with many folders', () async {
    for (var i = 0; i < 300; i++) {
      final dir = Directory(p.join(tmpDir.path, 'a', 'd$i'))..createSync();
      File(p.join(dir.path, 'f$i.txt')).writeAsStringSync('');
    }
    store.expandTreeLevel();
    await settle();
    store.expandTreeLevel();
    await settle();

    expect(
      names().where((n) => RegExp(r'^f\d+\.txt$').hasMatch(n)).length,
      300,
    );
  });

  test('does nothing outside tree view', () {
    SettingsStore.instance.fileViewMode.value = 'list';
    expect(store.expandTreeLevel(), isFalse);
    expect(store.collapseTree(), isFalse);
    expect(store.treeExpandedPaths.value, isEmpty);
  });
}
