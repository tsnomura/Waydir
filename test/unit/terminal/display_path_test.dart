import 'package:flutter_test/flutter_test.dart';
import 'package:waydir/core/platform/platform_paths.dart';
import 'package:waydir/core/settings/settings_store.dart';
import 'package:waydir/core/terminal/display_path.dart';
import 'package:waydir/core/terminal/msys_mounts.dart';
import 'package:waydir/features/navigation/breadcrumbs/crumb.dart';

void main() {
  final style = SettingsStore.instance.pathStyle;

  setUp(() => PlatformPaths.isWindowsOverrideForTesting = true);

  tearDown(() {
    PlatformPaths.isWindowsOverrideForTesting = null;
    style.value = DisplayPath.windowsStyle;
  });

  group('format', () {
    test('Windows style keeps paths and offers bash as the alternate', () {
      expect(DisplayPath.format(r'C:\Users\me'), r'C:\Users\me');
      expect(DisplayPath.formatAlternate(r'C:\Users\me'), '/c/Users/me');
    });

    test('bash style converts and offers Windows as the alternate', () {
      style.value = DisplayPath.bashStyle;

      expect(DisplayPath.format(r'D:\a b\c.txt'), '/d/a b/c.txt');
      expect(DisplayPath.format(r'C:\'), '/c');
      expect(DisplayPath.format(r'\\nas\share\x'), '//nas/share/x');
      expect(DisplayPath.formatAlternate(r'D:\a b'), r'D:\a b');
    });

    test('remote and virtual locations are left alone', () {
      style.value = DisplayPath.bashStyle;

      for (final path in ['sftp://me@host/home', 'smb://nas/x', 'tag://1']) {
        expect(DisplayPath.format(path), path);
        expect(DisplayPath.hasAlternate(path), isFalse);
      }
    });

    test('bash style has no effect off Windows', () {
      PlatformPaths.isWindowsOverrideForTesting = false;
      style.value = DisplayPath.bashStyle;

      expect(DisplayPath.usesBash, isFalse);
      expect(DisplayPath.format('/home/me'), '/home/me');
      expect(DisplayPath.hasAlternate('/home/me'), isFalse);
    });

    test('toggle switches back and forth', () {
      DisplayPath.toggle();
      expect(style.value, DisplayPath.bashStyle);
      DisplayPath.toggle();
      expect(style.value, DisplayPath.windowsStyle);
    });
  });

  group('resolveInput', () {
    const mounts = MsysMounts(root: r'C:\Git', mounts: [('/tmp', r'C:\Temp')]);
    Future<String> resolve(
      String input, {
      bool exists = true,
      MsysMounts? msys = mounts,
    }) => DisplayPath.resolveInput(
      input,
      exists: (_) async => exists,
      mounts: () => msys,
    );

    test('drive paths convert in either display style', () async {
      expect(await resolve('/c/Users/me'), r'C:\Users\me');
      expect(await resolve('/c'), r'C:\');
      style.value = DisplayPath.bashStyle;
      expect(await resolve('/d/x'), r'D:\x');
    });

    test('a trailing slash survives so suggestions list the folder', () async {
      expect(await resolve('/c/Users/'), r'C:\Users\');
      expect(await resolve('/c/'), r'C:\');
    });

    test('mounted paths follow the shell', () async {
      expect(await resolve('/tmp/a'), r'C:\Temp\a');
      expect(await resolve('/usr/bin'), r'C:\Git\usr\bin');
    });

    test('unknown rooted paths stay as typed', () async {
      expect(await resolve('/Users/me', exists: false), '/Users/me');
      expect(await resolve('/usr/bin', msys: null), '/usr/bin');
    });

    test('Windows, UNC and remote input is untouched', () async {
      for (final input in [
        r'C:\Users',
        'C:/Users',
        '//nas/share',
        r'\\nas\share',
        'sftp://me@host/home',
      ]) {
        expect(await resolve(input), input);
      }
    });

    test('off Windows a one-letter root folder is not a drive', () async {
      PlatformPaths.isWindowsOverrideForTesting = false;

      expect(await resolve('/c/Users'), '/c/Users');
    });
  });

  group('breadcrumbs', () {
    List<String> labels(String path) => [
      for (final crumb in crumbsFromPath(path)) crumb.label,
    ];

    test('the root label follows the style, targets stay native', () {
      expect(labels(r'C:\Users\me'), [r'C:\', 'Users', 'me']);

      style.value = DisplayPath.bashStyle;

      expect(labels(r'C:\Users\me'), ['/c', 'Users', 'me']);
      expect(crumbsFromPath(r'C:\Users\me').map((c) => c.fullPath), [
        r'C:\',
        r'C:\Users',
        r'C:\Users\me',
      ]);
    });
  });
}
