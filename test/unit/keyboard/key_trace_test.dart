import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waydir/core/keyboard/key_trace.dart';

KeyDownEvent _down(
  PhysicalKeyboardKey physical,
  LogicalKeyboardKey logical, {
  String? character,
}) => KeyDownEvent(
  physicalKey: physical,
  logicalKey: logical,
  character: character,
  timeStamp: Duration.zero,
);

void main() {
  test('printable keys are hidden, other keys are named', () {
    expect(
      KeyTrace.keyLabel(
        _down(
          PhysicalKeyboardKey.keyA,
          LogicalKeyboardKey.keyA,
          character: 'a',
        ),
      ),
      'char',
    );
    expect(
      KeyTrace.keyLabel(
        _down(PhysicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowDown),
      ),
      'Arrow Down',
    );
    expect(
      KeyTrace.keyLabel(
        _down(
          PhysicalKeyboardKey.space,
          LogicalKeyboardKey.space,
          character: ' ',
        ),
      ),
      'Space',
    );
  });

  test('key-up events of printable keys are hidden too', () {
    expect(
      KeyTrace.keyLabel(
        const KeyUpEvent(
          physicalKey: PhysicalKeyboardKey.keyA,
          logicalKey: LogicalKeyboardKey.keyA,
          timeStamp: Duration.zero,
        ),
      ),
      'char',
    );
  });

  test('no focus is reported as none', () {
    expect(KeyTrace.focusLabel(null), 'none');
  });

  testWidgets('a focused node names its widget and ancestors', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Focus(focusNode: node, child: const Text('x')),
          ),
        ),
      ),
    );
    node.requestFocus();
    await tester.pump();

    final label = KeyTrace.focusLabel(FocusManager.instance.primaryFocus);
    expect(label, contains('#${node.hashCode.toRadixString(16)}'));
    expect(label, contains('Focus'));
    expect(label, contains('<Center'));
  });
}
