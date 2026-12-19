import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/core/models/file_entry.dart';
import 'package:waydir/features/launchers/launcher_def.dart';
import 'package:waydir/features/launchers/launcher_registry.dart';
import 'package:waydir/i18n/strings.g.dart';
import 'package:waydir/features/launchers/open_with_dialog.dart';
import 'package:waydir/ui/theme/app_theme.dart';

final _entry = FileEntry(
  name: 'model.stl',
  path: '/data/model.stl',
  type: FileItemType.file,
  size: 0,
  modified: DateTime(2026),
);

void main() {
  late Directory dir;
  late List<(String, List<String>)> runs;
  late List<String> systemOpens;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('open_with_dialog_test');
    runs = [];
    systemOpens = [];
  });

  tearDown(() async {
    await LauncherRegistry.instance.load(dir: dir);
    dir.deleteSync(recursive: true);
  });

  Future<void> pumpDialog(
    WidgetTester tester, {
    List<LauncherDef> launchers = const [],
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(),
        home: Scaffold(
          body: Center(
            child: OpenWithDialog(
              entry: _entry,
              launchers: launchers,
              launcherDir: dir,
              runLauncher: (def, files) async => runs.add((def.cmd, files)),
              openSystemDialog: (path) async => systemOpens.add(path),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tapOpen(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(t.openWith.open));
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();
  }

  List<Map<String, dynamic>> savedLaunchers() => [
    for (final f in dir.listSync().whereType<File>())
      if (f.path.endsWith('.json'))
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
  ];

  testWidgets('a typed command runs and is registered as a launcher', (
    tester,
  ) async {
    await pumpDialog(tester);
    await tester.enterText(find.byType(EditableText).first, '/opt/f3d/f3d');
    await tester.pump();
    await tapOpen(tester);

    expect(runs, hasLength(1));
    expect(runs.single.$1, '/opt/f3d/f3d');
    expect(runs.single.$2, ['/data/model.stl']);
    final saved = savedLaunchers();
    expect(saved, hasLength(1));
    expect(saved.single['name'], 'f3d');
    expect(saved.single['cmd'], '/opt/f3d/f3d');
    expect(saved.single['extensions'], ['stl']);
  });

  testWidgets(
    'a command matching a launcher extends it instead of adding one',
    (tester) async {
      File(p.join(dir.path, 'viewer.json')).writeAsStringSync(
        jsonEncode({
          'id': 'viewer',
          'name': 'Viewer',
          'context': 'open',
          'extensions': ['obj'],
          'cmd': '/opt/f3d/f3d',
          'args': ['%FILE%'],
        }),
      );
      await tester.runAsync(() => LauncherRegistry.instance.load(dir: dir));
      await pumpDialog(tester, launchers: LauncherRegistry.instance.all);
      await tester.tap(find.text(t.openWith.modeCustom));
      await tester.pump();
      await tester.enterText(find.byType(EditableText).first, '/opt/f3d/f3d');
      await tester.pump();
      await tapOpen(tester);

      final saved = savedLaunchers();
      expect(saved, hasLength(1));
      expect(saved.single['id'], 'viewer');
      expect(saved.single['extensions'], ['obj', 'stl']);
    },
  );

  testWidgets('the system applications button falls back to the OS chooser', (
    tester,
  ) async {
    await pumpDialog(tester);
    await tester.tap(find.text(t.openWith.systemDialog));
    await tester.pump();

    expect(systemOpens, ['/data/model.stl']);
    expect(runs, isEmpty);
  });
}
