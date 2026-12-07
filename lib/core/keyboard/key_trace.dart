import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../platform/app_dirs.dart';

class KeyTrace {
  KeyTrace._(this._file);

  final RandomAccessFile _file;

  static KeyTrace? _instance;

  static Future<void> startFromEnvironment() async {
    final value = Platform.environment['WAYDIR_KEY_TRACE'];
    if (_instance != null || value == null || value.isEmpty || value == '0') {
      return;
    }
    final dir = p.isAbsolute(value) ? value : await AppDirs.logs();
    await Directory(dir).create(recursive: true);
    final path = p.join(dir, 'key-trace-dart.log');
    final trace = KeyTrace._(File(path).openSync(mode: FileMode.append));
    _instance = trace;
    HardwareKeyboard.instance.addHandler(trace._onKey);
    FocusManager.instance.addListener(trace._onFocus);
    trace._write('dart start');
  }

  static String keyLabel(KeyEvent event) {
    final character = event.character;
    if (character != null && character.runes.any((r) => r > 0x20)) {
      return 'char';
    }

    if (event.logicalKey == LogicalKeyboardKey.space) return 'Space';
    final label = event.logicalKey.keyLabel;
    if (label.runes.length == 1) return 'char';

    return label.isEmpty
        ? '0x${event.logicalKey.keyId.toRadixString(16)}'
        : label;
  }

  static String focusLabel(FocusNode? node) {
    if (node == null) return 'none';
    final context = node.context;
    final parts = <String>[
      ?node.debugLabel,
      '#${node.hashCode.toRadixString(16)}',
    ];
    if (context != null) {
      parts.add(context.widget.runtimeType.toString());
      final ancestors = <String>[];
      context.visitAncestorElements((element) {
        final name = element.widget.runtimeType.toString();
        if (!name.startsWith('_') &&
            !name.startsWith('Focus') &&
            !name.contains('Semantics')) {
          ancestors.add(name);
        }

        return ancestors.length < 4;
      });
      if (ancestors.isNotEmpty) parts.add('<${ancestors.join('<')}');
    }

    return parts.join(' ');
  }

  bool _onKey(KeyEvent event) {
    final kind = switch (event) {
      KeyDownEvent() => 'down',
      KeyUpEvent() => 'up',
      KeyRepeatEvent() => 'repeat',
      _ => event.runtimeType.toString(),
    };
    final pressed = HardwareKeyboard.instance.logicalKeysPressed
        .where((k) => k.keyLabel.runes.length != 1)
        .map(
          (k) => k.keyLabel.isEmpty
              ? '0x${k.keyId.toRadixString(16)}'
              : k.keyLabel,
        )
        .join(',');
    _write(
      'dart key $kind ${keyLabel(event)} '
      'focus=${focusLabel(FocusManager.instance.primaryFocus)} '
      'pressed=[$pressed]',
    );

    return false;
  }

  void _onFocus() {
    _write(
      'dart focus ${focusLabel(FocusManager.instance.primaryFocus)} '
      'highlight=${FocusManager.instance.highlightMode.name}',
    );
  }

  void _write(String line) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final micros = (now.millisecond * 1000 + now.microsecond)
        .toString()
        .padLeft(6, '0');
    final ts = '${two(now.hour)}:${two(now.minute)}:${two(now.second)}.$micros';
    try {
      _file.writeStringSync('$ts $line\n');
    } on FileSystemException {
      return;
    }
  }
}
