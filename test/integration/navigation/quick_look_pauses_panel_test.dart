@Tags(<String>['integration'])
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/core/models/file_entry.dart';
import 'package:waydir/core/settings/settings_store.dart';
import 'package:waydir/features/navigation/navigation_store.dart';
import 'package:waydir/features/operations/operation_store.dart';
import 'package:waydir/features/quick_look/player/playback_registry.dart';
import 'package:waydir/features/quick_look/player/quick_look_playback_controller.dart';
import 'package:waydir/features/quick_look/quick_look.dart';
import 'package:waydir/i18n/strings.g.dart';
import 'package:waydir/ui/theme/app_theme.dart';

class _Panel extends QuickLookPlaybackController {
  final changes = <bool>[];

  @override
  void setSuspended(bool suspended) => changes.add(suspended);
}

void main() {
  testWidgets('the floating Quick Look suspends panels while open', (
    tester,
  ) async {
    late Directory dir;
    late OperationStore operations;
    late NavigationStore store;
    await tester.runAsync(() async {
      await SettingsStore.instance.load(executor: NativeDatabase.memory());
      dir = Directory.systemTemp.createTempSync('waydir_ql_panel_');
      File(p.join(dir.path, 'data.bin')).writeAsBytesSync([0, 1, 2]);
      operations = OperationStore();
      store = NavigationStore(
        operationStore: operations,
        initialPath: dir.path,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    final panel = _Panel();
    PlaybackRegistry.instance.register(panel, panel: true);
    late BuildContext context;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: AppTheme.build(),
          home: Builder(
            builder: (c) {
              context = c;

              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );

    unawaited(
      showQuickLook(
        context: context,
        store: store,
        explicitEntry: FileEntry.fromFileSystemEntity(
          File(p.join(dir.path, 'data.bin')),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(panel.changes.last, isTrue);

    Navigator.of(context).pop();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(panel.changes.last, isFalse);

    PlaybackRegistry.instance.unregister(panel);
    panel.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      store.dispose();
      operations.dispose();
      dir.deleteSync(recursive: true);
    });
    await tester.pump(const Duration(seconds: 2));
  });
}
