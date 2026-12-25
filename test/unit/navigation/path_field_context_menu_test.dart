import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waydir/core/platform/platform_paths.dart';
import 'package:waydir/features/navigation/copy_path_menu.dart';

void main() {
  String? copied;

  setUp(() {
    copied = null;
    PlatformPaths.isWindowsOverrideForTesting = true;
  });

  tearDown(() => PlatformPaths.isWindowsOverrideForTesting = null);

  Future<void> openMenu(
    WidgetTester tester,
    String text, {
    TextSelection? selection,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        if (call.method == 'Clipboard.hasStrings') return {'value': false};

        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final controller = TextEditingController(text: text);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            controller: controller,
            autofocus: true,
            contextMenuBuilder: pathFieldContextMenu,
          ),
        ),
      ),
    );
    await tester.pump();
    controller.selection =
        selection ?? TextSelection(baseOffset: 0, extentOffset: text.length);
    await tester.pump();
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditableText)) + const Offset(12, 8),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
  }

  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  testWidgets('a selected Windows path can be copied as bash', (tester) async {
    await openMenu(tester, r'C:\Users\me');

    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy as Bash Path'));
    await tester.pumpAndSettle();

    expect(copied, '/c/Users/me');
    expect(find.text('Copy as Bash Path'), findsNothing);
  }, variant: windows);

  testWidgets('a selected bash path can be copied as Windows', (tester) async {
    await openMenu(tester, '/d/a b/c');

    await tester.tap(find.text('Copy as Windows Path'));
    await tester.pumpAndSettle();

    expect(copied, r'D:\a b\c');
  }, variant: windows);

  testWidgets('a selection that is not a whole path has no extra item', (
    tester,
  ) async {
    await openMenu(tester, 'Users');

    expect(find.text('Copy'), findsOneWidget);
    expect(find.textContaining('Copy as'), findsNothing);
  }, variant: windows);
}
