import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../../core/logging/app_logger.dart';
import '../../../core/platform/app_dirs.dart';
import 'generator_def.dart';

/// Loads user-defined preview generators from `.json` files in the
/// generators support directory. Each generator maps a set of extensions to
/// an external command that renders a preview image for them.
///
/// These configs run arbitrary commands with the user's full privileges, the
/// same trust model as Waydir's Lua plugins: only extensions with a generator
/// you wrote or trust should be added here.
class GeneratorRegistry {
  GeneratorRegistry._();

  static final GeneratorRegistry instance = GeneratorRegistry._();

  final _byExtension = <String, List<GeneratorDef>>{};
  final _byFence = <String, List<GeneratorDef>>{};

  GeneratorDef? forExtension(String extension, GeneratorUse use) =>
      _firstFor(_byExtension[extension.toLowerCase()], use);

  GeneratorDef? forFence(String language) =>
      _firstFor(_byFence[language.toLowerCase()], GeneratorUse.markdown);

  static GeneratorDef? _firstFor(List<GeneratorDef>? defs, GeneratorUse use) {
    if (defs == null) return null;
    for (final def in defs) {
      if (def.usedFor(use)) return def;
    }

    return null;
  }

  Future<void> load() async {
    _byExtension.clear();
    _byFence.clear();
    final dirPath = await AppDirs.generators();
    final dir = Directory(dirPath);
    try {
      if (!await dir.exists()) return;
      final files = <File>[
        await for (final entity in dir.list())
          if (entity is File &&
              p.extension(entity.path).toLowerCase() == '.json')
            entity,
      ]..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
      for (final file in files) {
        await _loadFile(file);
      }
    } catch (error, stack) {
      log.warn(
        'quick-look',
        'failed to load preview generators',
        error: error,
        stack: stack,
      );
    }
  }

  @visibleForTesting
  void registerForTesting(GeneratorDef def) => _register(def);

  @visibleForTesting
  void clearForTesting() {
    _byExtension.clear();
    _byFence.clear();
  }

  void _register(GeneratorDef def) {
    for (final ext in def.extensions) {
      _add(_byExtension, ext, def, '.$ext');
    }
    for (final fence in def.fences) {
      _add(_byFence, fence, def, '```$fence');
    }
  }

  static void _add(
    Map<String, List<GeneratorDef>> map,
    String key,
    GeneratorDef def,
    String label,
  ) {
    final defs = map.putIfAbsent(key, () => []);
    for (final use in def.uses) {
      final existing = _firstFor(defs, use);
      if (existing == null) continue;
      log.warn(
        'quick-look',
        'generator "${def.id}" not used for ${use.key} on $label: already '
            'handled by "${existing.id}"',
      );
    }
    defs.add(def);
  }

  Future<void> _loadFile(File file) async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException(
          'generator file must contain a JSON object',
        );
      }
      _register(GeneratorDef.fromJson(decoded));
    } catch (error, stack) {
      log.warn(
        'quick-look',
        'skipping invalid generator file ${file.path}',
        error: error,
        stack: stack,
      );
    }
  }
}
