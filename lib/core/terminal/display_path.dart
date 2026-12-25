import '../platform/platform_paths.dart';
import '../settings/settings_store.dart';
import 'msys_mounts.dart';
import 'terminal_paths.dart';

class DisplayPath {
  DisplayPath._();

  static const windowsStyle = 'windows';
  static const bashStyle = 'bash';

  static final _convertible = RegExp(r'^(?:[A-Za-z]:|\\\\)');

  static bool get usesBash =>
      PlatformPaths.isWindows &&
      SettingsStore.instance.pathStyle.value == bashStyle;

  static bool hasAlternate(String path) =>
      PlatformPaths.isWindows && _convertible.hasMatch(path);

  static String format(String path) => _spell(path, bash: usesBash);

  static String formatAlternate(String path) => _spell(path, bash: !usesBash);

  static String _spell(String path, {required bool bash}) =>
      bash && hasAlternate(path)
      ? TerminalPaths.convert(path, TerminalPathStyle.msys)
      : path;

  static ({String path, bool bash})? otherSpelling(String text) {
    if (!PlatformPaths.isWindows) return null;
    if (_convertible.hasMatch(text)) {
      return (path: _spell(text, bash: true), bash: true);
    }
    if (!text.startsWith('/')) return null;
    final native = TerminalPaths.toNative(text, windows: true);

    return native == null ? null : (path: native, bash: false);
  }

  static void toggle() {
    SettingsStore.instance.pathStyle.value = usesBash
        ? windowsStyle
        : bashStyle;
  }

  static Future<String> resolveInput(
    String input, {
    required Future<bool> Function(String path) exists,
    MsysMounts? Function() mounts = MsysMounts.forDefaultShell,
  }) async {
    if (!PlatformPaths.isWindows ||
        !input.startsWith('/') ||
        input.startsWith('//')) {
      return input;
    }
    final onDrive = TerminalPaths.toNative(input, windows: true);
    if (onDrive != null) return _keepTrailing(input, onDrive);
    final msys = mounts();
    if (msys == null) return input;
    final mounted = TerminalPaths.toNative(input, windows: true, msys: msys);
    if (mounted == null || !await exists(mounted)) return input;

    return _keepTrailing(input, mounted);
  }

  static String _keepTrailing(String input, String native) =>
      input.endsWith('/') && !native.endsWith(r'\') ? '$native\\' : native;
}
