import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waydir/features/drives/drive_store.dart';
import 'package:waydir/features/operations/operation_store.dart';
import 'package:waydir/features/tabs/tab_chip.dart';
import 'package:waydir/features/tabs/tab_strip.dart';
import 'package:waydir/features/tabs/tabs_store.dart';
import 'package:waydir/i18n/strings.g.dart';
import 'package:waydir/ui/icons/waydir_icons.dart';
import 'package:waydir/ui/overlays/context_menu.dart';
import 'package:waydir/ui/theme/app_theme.dart';

void main() {
  late OperationStore ops;
  late TabsStore tabs;

  setUp(() {
    driveStore.drives.value = [];
    ops = OperationStore();
    tabs = TabsStore.fromPaths(
      operationStore: ops,
      paths: const [
        '/alpha/docs',
        '/beta/docs',
        'sftp://user@host/remote/unique',
      ],
      activeTabIndex: 1,
    );
    addTearDown(() {
      dismissAllContextMenus();
      tabs.dispose();
      ops.dispose();
    });
  });

  group('buildTabListMenuItems', () {
    test(
      'lists all tabs in order with active check and duplicate parent hints',
      () {
        final items = buildTabListMenuItems(tabs);

        expect(items.length, 3);
        expect(items.map((i) => i.label), ['docs', 'docs', 'unique']);
        expect(
          items.map((i) => i.action),
          tabs.tabs.value.map((tab) => '$selectTabActionPrefix${tab.id}'),
        );
        expect(items[0].icon, WaydirIconsRegular.folder);
        expect(items[1].icon, WaydirIconsRegular.check);
        expect(items[2].icon, WaydirIconsRegular.desktopTower);
        expect(items[0].shortcut, 'alpha');
        expect(items[1].shortcut, 'beta');
        expect(items[2].shortcut, isNull);
        for (final item in items) {
          expect(item.trailingIcon, WaydirIconsRegular.x);
          expect(item.onTrailingTap, isNotNull);
        }
      },
    );

    test('omits trailing close button when only one tab remains', () {
      final singleOps = OperationStore();
      final singleTabs = TabsStore.fromPaths(
        operationStore: singleOps,
        paths: const ['/only/folder'],
      );
      addTearDown(() {
        singleTabs.dispose();
        singleOps.dispose();
      });

      final items = buildTabListMenuItems(singleTabs);

      expect(items.length, 1);
      expect(items.single.trailingIcon, isNull);
      expect(items.single.onTrailingTap, isNull);
    });
  });

  group('handleSelectTabAction', () {
    test(
      'switches active tab for matching action and ignores unrelated actions',
      () {
        final firstId = tabs.tabs.value.first.id;
        final thirdId = tabs.tabs.value[2].id;

        expect(handleSelectTabAction(tabs, 'move_to_other_pane'), isFalse);
        expect(tabs.activeIndex.value, 1);

        expect(
          handleSelectTabAction(tabs, '$selectTabActionPrefix$thirdId'),
          isTrue,
        );
        expect(tabs.activeIndex.value, 2);

        expect(
          handleSelectTabAction(tabs, '$selectTabActionPrefix$firstId'),
          isTrue,
        );
        expect(tabs.activeIndex.value, 0);
      },
    );
  });

  testWidgets(
    'context menu scrolls and ellipsizes long labels without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(400, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final longLabel = 'a' * 120;
      String? picked;
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                ctx = context;

                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      showContextMenu(
        context: ctx,
        position: const Offset(10, 10),
        items: [
          ContextMenuItem(
            icon: WaydirIconsRegular.folder,
            label: longLabel,
            action: 'long',
          ),
          for (var i = 1; i < 30; i++)
            ContextMenuItem(
              icon: WaydirIconsRegular.folder,
              label: 'Tab $i',
              action: 'tab:$i',
            ),
        ],
        onSelect: (action) => picked = action,
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Tab 2'));
      await tester.pumpAndSettle();
      expect(picked, 'tab:2');
    },
  );

  testWidgets(
    'right-clicking a tab chip opens one menu with move and tab list',
    (tester) async {
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: AppTheme.build(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: TabStrip(tabsStore: tabs),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chipCenter = tester.getCenter(find.text('unique'));
      await tester.tapAt(chipCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();

      expect(find.text(t.menu.moveTabToOtherPane), findsOneWidget);
      expect(find.text('alpha'), findsOneWidget);
      expect(find.text('beta'), findsOneWidget);

      await tester.tap(find.text('alpha'));
      await tester.pumpAndSettle();
      expect(tabs.activeIndex.value, 0);
    },
  );

  testWidgets('right-clicking empty tab strip space opens only tab list menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: AppTheme.build(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: TabStrip(tabsStore: tabs),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tapAt(const Offset(700, 15), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();

    expect(find.text(t.menu.moveTabToOtherPane), findsNothing);
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('beta'), findsOneWidget);

    await tester.tap(find.text('beta'));
    await tester.pumpAndSettle();
    expect(tabs.activeIndex.value, 1);
  });

  testWidgets(
    'tab menu close buttons close tabs without dismissing and hide at one tab',
    (tester) async {
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: AppTheme.build(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: TabStrip(tabsStore: tabs),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapAt(
        tester.getCenter(find.text('unique')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();

      final closeButtons = find.byTooltip(t.keybindings.closeTab);
      expect(closeButtons, findsNWidgets(3));

      await tester.tap(closeButtons.first);
      await tester.pumpAndSettle();

      expect(tabs.tabs.value.length, 2);
      expect(find.text('alpha'), findsNothing);
      expect(find.text('beta'), findsNothing);
      expect(find.byTooltip(t.keybindings.closeTab), findsNWidgets(2));

      await tester.tap(find.byTooltip(t.keybindings.closeTab).last);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(tabs.tabs.value.length, 1);
      expect(find.byTooltip(t.keybindings.closeTab), findsNothing);
      expect(find.text(t.menu.moveTabToOtherPane), findsNothing);
      expect(find.text('docs'), findsWidgets);

      await tester.tap(find.text('docs').last);
      await tester.pumpAndSettle();
      expect(tabs.activeIndex.value, 0);
    },
  );

  testWidgets('empty tab strip menu close buttons close tabs', (tester) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: AppTheme.build(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: TabStrip(tabsStore: tabs),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tapAt(const Offset(700, 15), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();

    final closeButtons = find.byTooltip(t.keybindings.closeTab);
    expect(closeButtons, findsNWidgets(3));

    await tester.tap(closeButtons.at(1));
    await tester.pumpAndSettle();

    expect(tabs.tabs.value.length, 2);
    expect(find.text('beta'), findsNothing);
    expect(find.byTooltip(t.keybindings.closeTab), findsNWidgets(2));
  });
}
