import 'dart:io';

import 'package:path/path.dart' as p;

import 'launcher_def.dart';

class LauncherRunner {
  LauncherRunner._();

  static String get waydirExecutable => Platform.resolvedExecutable;

  static String resolveCommand(LauncherDef def, {String? waydir}) =>
      def.cmd.replaceAll('%WAYDIR%', waydir ?? waydirExecutable);

  static List<List<String>> commandLines(
    LauncherDef def, {
    List<String> files = const [],
    String? left,
    String? right,
    String? waydir,
  }) {
    final self = waydir ?? waydirExecutable;
    List<String> substitute(String? file) {
      final out = <String>[];
      for (final arg in def.args) {
        if (arg == '%FILES%') {
          out.addAll(files);
          continue;
        }
        final dir = file != null
            ? p.dirname(file)
            : files.isNotEmpty
            ? p.dirname(files.first)
            : left != null
            ? p.dirname(left)
            : '';
        out.add(
          arg
              .replaceAll('%FILES%', files.join(' '))
              .replaceAll('%FILE%', file ?? (files.isEmpty ? '' : files.first))
              .replaceAll('%DIR%', dir)
              .replaceAll('%LEFT%', left ?? '')
              .replaceAll('%RIGHT%', right ?? '')
              .replaceAll('%WAYDIR%', self),
        );
      }

      return out;
    }

    if (def.context == LauncherContext.compare || def.takesAllFiles) {
      return [substitute(null)];
    }

    return [for (final file in files) substitute(file)];
  }

  static (String, List<String>) launchTarget(
    String command,
    List<String> args, {
    bool? isMacOS,
  }) {
    final mac = isMacOS ?? Platform.isMacOS;
    if (mac && command.toLowerCase().endsWith('.app')) {
      return ('open', ['-a', command, ...args]);
    }

    return (command, args);
  }

  static Future<void> run(
    LauncherDef def, {
    List<String> files = const [],
    String? left,
    String? right,
  }) async {
    final cmd = resolveCommand(def);
    for (final args in commandLines(
      def,
      files: files,
      left: left,
      right: right,
    )) {
      final (exe, argv) = launchTarget(cmd, args);
      await Process.start(exe, argv, mode: ProcessStartMode.detached);
    }
  }
}
