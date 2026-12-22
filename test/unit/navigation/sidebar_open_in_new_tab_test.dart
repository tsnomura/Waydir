import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waydir/features/navigation/sidebar/sidebar_item_row.dart';
import 'package:waydir/features/navigation/sidebar/sidebar_models.dart';
import 'package:waydir/i18n/strings.g.dart';
import 'package:waydir/ui/icons/waydir_icons.dart';
import 'package:waydir/ui/theme/app_theme.dart';

void main() {
  Future<void> pumpRow(
    WidgetTester tester, {
    required bool openInNewTabByDefault,
    bool isMounted = true,
    bool opensWhenUnmounted = false,
    required ValueChanged<String> onTap,
    VoidCallback? onMiddleTap,
    VoidCallback? onOpenOtherPaneNewTab,
  }) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: AppTheme.build(),
          home: Scaffold(
            body: SidebarItemRow(
              item: const SidebarItem(
                'Projects',
                WaydirIconsRegular.folder,
                '/tmp/projects',
              ),
              isSelected: false,
              isMounted: isMounted,
              opensWhenUnmounted: opensWhenUnmounted,
              openInNewTabByDefault: openInNewTabByDefault,
              onTap: onTap,
              onMiddleTap: onMiddleTap,
              onOpenOtherPaneNewTab: onOpenOtherPaneNewTab,
              onDropFiles: (paths, {bool move = false}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('SidebarItemRow openInNewTabByDefault = true', () {
    testWidgets('plain click opens in new tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: true,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
        onOpenOtherPaneNewTab: () => events.add('other_pane'),
      );

      await tester.tap(find.text('Projects'));
      await tester.pumpAndSettle();

      expect(events, ['new_tab']);
    });

    testWidgets('Ctrl+click opens in current tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: true,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
        onOpenOtherPaneNewTab: () => events.add('other_pane'),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      try {
        await tester.tap(find.text('Projects'));
        await tester.pumpAndSettle();
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }

      expect(events, ['current:/tmp/projects']);
    });

    testWidgets('Shift+click opens in other pane new tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: true,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
        onOpenOtherPaneNewTab: () => events.add('other_pane'),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      try {
        await tester.tap(find.text('Projects'));
        await tester.pumpAndSettle();
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }

      expect(events, ['other_pane']);
    });

    testWidgets('middle click opens in new tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: true,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
      );

      await tester.tap(find.text('Projects'), buttons: kTertiaryButton);
      await tester.pumpAndSettle();

      expect(events, ['new_tab']);
    });

    testWidgets('unmounted row without opensWhenUnmounted invokes onTap', (
      tester,
    ) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: true,
        isMounted: false,
        opensWhenUnmounted: false,
        onTap: (path) => events.add('mount:$path'),
        onMiddleTap: () => events.add('new_tab'),
      );

      await tester.tap(find.text('Projects'));
      await tester.pumpAndSettle();

      expect(events, ['mount:/tmp/projects']);
    });

    testWidgets('unmounted row with opensWhenUnmounted opens in new tab', (
      tester,
    ) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: true,
        isMounted: false,
        opensWhenUnmounted: true,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
      );

      await tester.tap(find.text('Projects'));
      await tester.pumpAndSettle();

      expect(events, ['new_tab']);
    });
  });

  group('SidebarItemRow openInNewTabByDefault = false', () {
    testWidgets('plain click opens in current tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: false,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
        onOpenOtherPaneNewTab: () => events.add('other_pane'),
      );

      await tester.tap(find.text('Projects'));
      await tester.pumpAndSettle();

      expect(events, ['current:/tmp/projects']);
    });

    testWidgets('Ctrl+click opens in new tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: false,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
        onOpenOtherPaneNewTab: () => events.add('other_pane'),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      try {
        await tester.tap(find.text('Projects'));
        await tester.pumpAndSettle();
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }

      expect(events, ['new_tab']);
    });

    testWidgets('middle click opens in new tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: false,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
      );

      await tester.tap(find.text('Projects'), buttons: kTertiaryButton);
      await tester.pumpAndSettle();

      expect(events, ['new_tab']);
    });

    testWidgets('Shift+click opens in other pane new tab', (tester) async {
      final events = <String>[];
      await pumpRow(
        tester,
        openInNewTabByDefault: false,
        onTap: (path) => events.add('current:$path'),
        onMiddleTap: () => events.add('new_tab'),
        onOpenOtherPaneNewTab: () => events.add('other_pane'),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      try {
        await tester.tap(find.text('Projects'));
        await tester.pumpAndSettle();
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }

      expect(events, ['other_pane']);
    });
  });
}
