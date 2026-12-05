import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/platform/app_dirs.dart';
import 'launcher_def.dart';

class LauncherRegistry {
  LauncherRegistry._();

  static final LauncherRegistry instance = LauncherRegistry._();

  final _launchers = <LauncherDef>[];
  final _pathsById = <String, String>{};

  List<LauncherDef> get all => List.unmodifiable(_launchers);

  List<LauncherDef> openLaunchers({int count = 1}) => [
    for (final l in _launchers)
      if (l.context == LauncherContext.open && l.acceptsCount(count)) l,
  ];

  static String sanitizeId(String raw) {
    final cleaned = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');

    return cleaned.isEmpty ? 'launcher' : cleaned;
  }

  Future<String> nextAvailableId(String raw, {Directory? dir}) async {
    final targetDir = dir ?? Directory(await AppDirs.launchers());
    final base = sanitizeId(raw);
    var candidate = base;
    var n = 2;
    while (byId(candidate) != null ||
        File(p.join(targetDir.path, '$candidate.json')).existsSync()) {
      candidate = '$base-$n';
      n++;
    }

    return candidate;
  }

  List<LauncherDef> forOpen(String extension, {int count = 1}) => [
    for (final l in _launchers)
      if (l.context == LauncherContext.open &&
          l.matchesExtension(extension) &&
          l.acceptsCount(count))
        l,
  ];

  LauncherDef? defaultForOpen(String extension) {
    for (final l in forOpen(extension)) {
      if (l.isDefault) return l;
    }

    return null;
  }

  List<LauncherDef> forCompare(String extension) => [
    for (final l in _launchers)
      if (l.context == LauncherContext.compare && l.matchesExtension(extension))
        l,
  ];

  LauncherDef? defaultForCompare(String extension) {
    final matches = forCompare(extension);
    int rank(LauncherDef l) => (l.isDefault ? 0 : 2) + (l.matchesAll ? 1 : 0);
    LauncherDef? best;
    for (final l in matches) {
      if (best == null || rank(l) < rank(best)) best = l;
    }

    return best;
  }

  LauncherDef? byId(String id) {
    for (final l in _launchers) {
      if (l.id == id) return l;
    }

    return null;
  }

  Future<void> load({Directory? dir}) async {
    _launchers.clear();
    _pathsById.clear();
    final targetDir = dir ?? Directory(await AppDirs.launchers());
    try {
      if (!await targetDir.exists()) return;
      final files = <File>[
        await for (final entity in targetDir.list())
          if (entity is File &&
              p.extension(entity.path).toLowerCase() == '.json')
            entity,
      ]..sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        await _loadFile(file);
      }
    } catch (error, stack) {
      log.warn(
        'launchers',
        'failed to load launchers',
        error: error,
        stack: stack,
      );
    }
  }

  Future<LauncherDef> saveNew({
    required String name,
    required List<String> extensions,
    required String cmd,
    required List<String> args,
    bool isDefault = false,
    String? id,
    Directory? dir,
  }) async {
    final targetDir = dir ?? Directory(await AppDirs.launchers());
    await targetDir.create(recursive: true);
    final normalizedExts = <String>{
      for (final e in extensions)
        if (e.trim().replaceFirst(RegExp(r'^\.'), '').isNotEmpty)
          e.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), ''),
    }.toList();
    if (normalizedExts.isEmpty) normalizedExts.add(LauncherDef.wildcard);
    final effectiveDefault =
        isDefault && !normalizedExts.contains(LauncherDef.wildcard);
    final trimmedName = name.trim();
    final trimmedCmd = cmd.trim();
    final effectiveName = trimmedName.isEmpty
        ? p.basenameWithoutExtension(trimmedCmd)
        : trimmedName;
    final resolvedId = (id != null && id.trim().isNotEmpty)
        ? sanitizeId(id)
        : await nextAvailableId(effectiveName, dir: targetDir);
    final json = <String, dynamic>{
      'id': resolvedId,
      'name': effectiveName,
      'context': 'open',
      'extensions': normalizedExts,
      'cmd': trimmedCmd,
      'args': args.isEmpty ? const ['%FILE%'] : args,
      'default': effectiveDefault,
    };
    final parsed = LauncherDef.fromJson(json);
    final file = File(p.join(targetDir.path, '$resolvedId.json'));
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(json));
    await load(dir: targetDir);

    return byId(resolvedId) ?? parsed;
  }

  Future<LauncherDef?> addExtension(
    String id,
    String extension, {
    Directory? dir,
  }) async {
    final existing = byId(id);
    if (existing == null) return null;
    final ext = extension.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (ext.isEmpty) return existing;
    final targetDir = dir ?? Directory(await AppDirs.launchers());
    final filePath = _pathsById[id] ?? p.join(targetDir.path, '$id.json');
    final file = File(filePath);
    if (!await file.exists()) return null;
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map<String, dynamic>) return null;
    final List<String> updatedExts;
    if (ext == LauncherDef.wildcard) {
      updatedExts = [LauncherDef.wildcard];
      decoded['default'] = false;
    } else {
      updatedExts = [...existing.extensions];
      if (!updatedExts.contains(ext) &&
          !updatedExts.contains(LauncherDef.wildcard)) {
        updatedExts.add(ext);
      }
    }
    decoded['extensions'] = updatedExts;
    final parsed = LauncherDef.fromJson(decoded);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(decoded),
    );
    await load(dir: targetDir);

    return byId(id) ?? parsed;
  }

  Future<void> _loadFile(File file) async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('launcher file must contain a JSON object');
      }
      final def = LauncherDef.fromJson(decoded);
      if (byId(def.id) != null) {
        log.warn('launchers', 'duplicate launcher id "${def.id}" skipped');

        return;
      }
      _launchers.add(def);
      _pathsById[def.id] = file.path;
    } catch (error, stack) {
      log.warn(
        'launchers',
        'skipping invalid launcher file ${file.path}',
        error: error,
        stack: stack,
      );
    }
  }
}
