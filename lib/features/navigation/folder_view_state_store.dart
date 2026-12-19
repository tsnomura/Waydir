import 'dart:convert';

import '../../core/logging/app_logger.dart';
import '../../core/settings/settings_store.dart';

class FolderViewState {
  final Set<String> selectedPaths;
  final String? cursorPath;
  final double? cursorRow;
  final Set<String> treeExpanded;

  const FolderViewState({
    required this.selectedPaths,
    required this.cursorPath,
    this.cursorRow,
    this.treeExpanded = const {},
  });
}

class FolderViewStateStore {
  final _cache = <String, FolderViewState>{};

  Future<void> save(
    String path, {
    required String? cursorPath,
    required Set<String> selectedPaths,
    required double? cursorRow,
    required Set<String> treeExpanded,
  }) async {
    if (path.isEmpty) return;
    final s = SettingsStore.instance;
    if (!s.rememberFolderState.value) return;
    final selected = Set<String>.from(selectedPaths);
    final expanded = Set<String>.from(treeExpanded);
    _cache[path] = FolderViewState(
      selectedPaths: selected,
      cursorPath: cursorPath,
      cursorRow: cursorRow,
      treeExpanded: expanded,
    );
    if (!s.isLoaded) return;
    final encoded = selected.isEmpty ? null : jsonEncode(selected.toList());
    try {
      await s.db.setFolderViewState(
        path,
        cursorPath: cursorPath,
        selectedPaths: encoded,
        cursorViewportRow: cursorRow,
        treeExpandedPaths: expanded.isEmpty
            ? null
            : jsonEncode(expanded.toList()),
      );
    } catch (e, st) {
      log.warn(
        'navigation',
        'failed to save folder state',
        error: e,
        stack: st,
      );
    }
  }

  Future<FolderViewState?> load(String path) async {
    final s = SettingsStore.instance;
    if (!s.rememberFolderState.value) return null;
    final cached = _cache[path];
    if (cached != null || !s.isLoaded) return cached;
    try {
      final pref = await s.db.getFolderViewState(path);
      if (pref == null) return null;
      final selected = _decodePathSet(pref.selectedPaths);
      final expanded = _decodePathSet(pref.treeExpandedPaths);
      if (pref.cursorPath == null && selected.isEmpty && expanded.isEmpty) {
        return null;
      }
      final state = FolderViewState(
        selectedPaths: selected,
        cursorPath: pref.cursorPath,
        cursorRow: pref.cursorViewportRow,
        treeExpanded: expanded,
      );
      _cache[path] = state;

      return state;
    } catch (e, st) {
      log.warn(
        'navigation',
        'failed to restore folder state',
        error: e,
        stack: st,
      );

      return null;
    }
  }

  static Set<String> _decodePathSet(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.whereType<String>().toSet();
    } catch (e, st) {
      log.warn(
        'navigation',
        'failed to decode stored folder paths',
        error: e,
        stack: st,
      );
    }

    return const {};
  }
}
