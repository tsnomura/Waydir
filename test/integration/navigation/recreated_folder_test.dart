@Tags(<String>['integration'])
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:signals/signals.dart';
import 'package:waydir/core/settings/settings_store.dart';
import 'package:waydir/features/navigation/navigation_store.dart';
import 'package:waydir/features/operations/operation_store.dart';

void main() {
  late Directory tmpDir;
  late Directory folder;
  late OperationStore operationStore;
  late NavigationStore store;

  setUpAll(() async {
    await SettingsStore.instance.load(executor: NativeDatabase.memory());
  });

  List<String> names() => [for (final f in store.files.value) f.name];

  Future<void> waitFor(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> settle() async {
    await waitFor(() => !store.isLoading.value);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  void fill(String name) {
    folder.createSync();
    File(p.join(folder.path, name)).writeAsStringSync('x');
  }

  setUp(() async {
    tmpDir = Directory.systemTemp.createTempSync('waydir_recreated_');
    folder = Directory(p.join(tmpDir.path, 'work'));
    fill('old.txt');
    operationStore = OperationStore();
    store = NavigationStore(
      operationStore: operationStore,
      initialPath: folder.path,
    );
    await settle();
    expect(store.loadError.value, isNull);
    expect(names(), ['old.txt']);
  });

  tearDown(() {
    store.dispose();
    operationStore.dispose();
    if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
  });

  test('a shown folder deleted and recreated later shows its files', () async {
    folder.deleteSync(recursive: true);
    await waitFor(() => names().isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    fill('new.txt');

    await waitFor(() => names().contains('new.txt'));
    expect(names(), ['new.txt']);
  });

  test('a shown folder replaced at once shows its new files', () async {
    folder.deleteSync(recursive: true);
    fill('new.txt');

    await waitFor(() => names().contains('new.txt'));
    expect(names(), ['new.txt']);
  });

  test('a shown folder moved away and recreated shows its files', () async {
    folder.renameSync(p.join(tmpDir.path, 'moved'));
    fill('new.txt');

    await waitFor(() => names().contains('new.txt'));
    expect(names(), ['new.txt']);
  });

  test('a recreated folder keeps following changes', () async {
    folder.deleteSync(recursive: true);
    await settle();
    fill('new.txt');
    await store.reload();
    await settle();
    File(p.join(folder.path, 'later.txt')).writeAsStringSync('x');

    await waitFor(() => names().contains('later.txt'));
    expect(names(), containsAll(['new.txt', 'later.txt']));
  });

  test('a file created right after the listing is not missed', () async {
    final other = Directory(p.join(tmpDir.path, 'other'))..createSync();
    var loading = false;
    final dispose = effect(() {
      if (store.currentPath.value != other.path) return;
      if (store.isLoading.value) {
        loading = true;
      } else if (loading) {
        File(p.join(other.path, 'late.txt')).writeAsStringSync('x');
      }
    });
    store.navigateTo(other.path);

    await waitFor(() => names().contains('late.txt'));
    dispose();
    expect(names(), ['late.txt']);
  });
}
