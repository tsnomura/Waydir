import 'dart:async';

import 'package:signals/signals.dart';

import '../../core/fs/file_system_service.dart';
import '../../core/locations/location_uri.dart';
import '../../core/logging/app_logger.dart';
import '../../core/models/file_entry.dart';
import '../../core/platform/platform_paths.dart';
import '../../core/platform/trash_location.dart';
import '../../core/settings/settings_store.dart';
import 'folder_view_state_store.dart';
import 'item_cursor.dart';

class TreeExpansionController {
  static const _flushInterval = Duration(milliseconds: 100);

  final treeExpandedPaths = signal<Set<String>>({});
  final treeLoadingPaths = signal<Set<String>>({});
  final treeChildren = signal<Map<String, List<FileEntry>>>({});

  final ItemCursor cursorIndex;
  final ItemCursor anchorIndex;
  final List<FileTreeRow> Function() treeRows;
  final FileEntry? Function() pendingCreate;
  final void Function(int delta) moveCursor;
  final Future<List<FileEntry>> Function(String path) loadTrash;
  final Future<List<FileEntry>> Function(String logical, LocationUri uri)
  listSmbHostShares;
  final Future<List<FileEntry>> Function(String path, String host)
  listWindowsUncShares;
  final Future<String?> Function(String logical) resolvePhysicalDestination;
  final void Function() onChildrenLoaded;

  void Function()? _loadDisposer;
  int _generation = 0;

  TreeExpansionController({
    required this.cursorIndex,
    required this.anchorIndex,
    required this.treeRows,
    required this.pendingCreate,
    required this.moveCursor,
    required this.loadTrash,
    required this.listSmbHostShares,
    required this.listWindowsUncShares,
    required this.resolvePhysicalDestination,
    required this.onChildrenLoaded,
  });

  void startLoadEffect() {
    _loadDisposer = effect(() {
      if (SettingsStore.instance.fileViewMode.value != 'tree') return;
      final children = treeChildren.value;
      final loading = treeLoadingPaths.value;
      final missing = [
        for (final row in treeRows())
          if (row.expanded &&
              !row.entry.isGhost &&
              !children.containsKey(row.entry.path) &&
              !loading.contains(row.entry.path))
            row.entry.path,
      ];
      if (missing.isEmpty) return;
      scheduleMicrotask(() => _loadChildrenPaths(missing));
    });
  }

  List<FileEntry> withTreeChildren(List<FileEntry> entries) => [
    ...entries,
    for (final children in treeChildren.value.values) ...children,
  ];

  bool toggleCursorFolder() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final idx = cursorIndex.value;
    final rows = treeRows();
    if (idx < 0 || idx >= rows.length) return false;
    final entry = rows[idx].entry;
    if (entry.type != FileItemType.folder) return false;
    toggleFolder(entry);

    return true;
  }

  bool expandOrDescendCursor() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final idx = cursorIndex.value;
    final rows = treeRows();
    if (idx < 0 || idx >= rows.length) return false;
    final row = rows[idx];
    if (row.entry.type != FileItemType.folder) return false;
    if (!row.expanded) {
      toggleFolder(row.entry);
    } else {
      moveCursor(1);
    }

    return true;
  }

  bool collapseOrAscendCursor() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final idx = cursorIndex.value;
    final rows = treeRows();
    if (idx < 0 || idx >= rows.length) return false;
    final row = rows[idx];
    if (row.entry.type == FileItemType.folder && row.expanded) {
      toggleFolder(row.entry);

      return true;
    }
    for (var i = idx - 1; i >= 0; i--) {
      if (rows[i].depth < row.depth) {
        cursorIndex.value = i;

        return true;
      }
    }

    return false;
  }

  void toggleFolder(FileEntry entry) {
    if (entry.type != FileItemType.folder) return;
    final path = entry.path;
    final expanded = Set<String>.from(treeExpandedPaths.value);
    if (expanded.remove(path)) {
      treeExpandedPaths.value = expanded;

      return;
    }
    expanded.add(path);
    treeExpandedPaths.value = expanded;
    if (!entry.isGhost && !treeChildren.value.containsKey(path)) {
      _loadChildrenPaths([path]);
    }
  }

  bool expandLevel() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final pending = pendingCreate();
    var level = -1;
    var paths = <String>[];
    for (final row in treeRows()) {
      if (row.entry.type != FileItemType.folder ||
          row.expanded ||
          identical(row.entry, pending)) {
        continue;
      }
      if (level < 0 || row.depth < level) {
        level = row.depth;
        paths = [];
      }
      if (row.depth == level) paths.add(row.entry.path);
    }
    if (paths.isEmpty) return false;
    updateExpansion(expand: paths);

    return true;
  }

  bool collapseAll() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    if (treeExpandedPaths.value.isEmpty) return false;
    final rows = treeRows();
    var idx = cursorIndex.value;
    if (idx >= 0 && idx < rows.length && rows[idx].depth > 0) {
      while (idx > 0 && rows[idx].depth > 0) {
        idx--;
      }
      cursorIndex.value = idx;
      anchorIndex.value = idx;
    }
    treeExpandedPaths.value = {};

    return true;
  }

  void updateExpansion({
    Iterable<String> expand = const [],
    Iterable<String> collapse = const [],
  }) {
    final current = treeExpandedPaths.value;
    final next = Set<String>.from(current)
      ..removeAll(collapse)
      ..addAll(expand);
    if (next.length == current.length && next.containsAll(current)) return;
    treeExpandedPaths.value = next;
  }

  void clear() {
    _generation++;
    treeExpandedPaths.value = {};
    treeLoadingPaths.value = {};
    treeChildren.value = {};
  }

  Future<void> reloadExpanded() async {
    if (SettingsStore.instance.fileViewMode.value != 'tree') {
      if (treeChildren.value.isNotEmpty) {
        treeChildren.value = {};
      }

      return;
    }
    final gen = _generation;
    final reloaded = <String>{};
    while (gen == _generation) {
      final batchPaths = [
        for (final row in treeRows())
          if (row.expanded &&
              !row.entry.isGhost &&
              !reloaded.contains(row.entry.path))
            row.entry.path,
      ];
      if (batchPaths.isEmpty) break;
      reloaded.addAll(batchPaths);
      await _loadChildrenPaths(batchPaths);
    }
    if (gen != _generation) return;
    final visibleExpanded = {
      for (final row in treeRows())
        if (row.expanded && !row.entry.isGhost) row.entry.path,
    };
    final currentChildren = treeChildren.value;
    if (currentChildren.keys.any((k) => !visibleExpanded.contains(k))) {
      treeChildren.value = {
        for (final MapEntry(:key, :value) in currentChildren.entries)
          if (visibleExpanded.contains(key)) key: value,
      };
    }
  }

  Future<void> refreshPath(String path) async {
    if (!treeChildren.value.containsKey(path) &&
        !treeExpandedPaths.value.contains(path)) {
      return;
    }
    await _loadChildrenPaths([path]);
  }

  Future<Map<String, List<FileEntry>>> preloadToCursor(
    String folder,
    FolderViewState state,
  ) async {
    final cursorPath = state.cursorPath;
    if (cursorPath == null || state.treeExpanded.isEmpty) return const {};
    if (SettingsStore.instance.fileViewMode.value != 'tree') return const {};
    final chain = <String>[];
    var dir = PlatformPaths.parentOf(cursorPath);
    while (dir != folder && dir.length > folder.length) {
      if (!state.treeExpanded.contains(dir)) return const {};
      chain.add(dir);
      final parent = PlatformPaths.parentOf(dir);
      if (parent == dir) break;
      dir = parent;
    }
    final loaded = <String, List<FileEntry>>{};
    await Future.wait([
      for (final path in chain)
        _listChildrenPath(path)
            .then((entries) => loaded[path] = entries)
            .catchError((Object e) => loaded[path] = const <FileEntry>[]),
    ]);

    return loaded;
  }

  void restoreState(
    Set<String> expanded,
    Map<String, List<FileEntry>> preloadedChildren,
  ) {
    if (expanded.isEmpty) return;
    treeExpandedPaths.value = Set<String>.from(expanded);
    if (preloadedChildren.isNotEmpty) {
      treeChildren.value = {...treeChildren.value, ...preloadedChildren};
    }
  }

  Future<void> _loadChildrenPaths(List<String> requested) async {
    final gen = _generation;
    final loading = treeLoadingPaths.value;
    final paths = [
      for (final path in requested)
        if (!loading.contains(path)) path,
    ];
    if (paths.isEmpty) return;
    treeLoadingPaths.value = {...loading, ...paths};
    final listed = <String, List<FileEntry>>{};
    Timer? flushTimer;

    void flush() {
      flushTimer?.cancel();
      flushTimer = null;
      if (listed.isEmpty) return;
      final awaited = treeLoadingPaths.value;
      final ready = {
        for (final MapEntry(:key, :value) in listed.entries)
          if (awaited.contains(key)) key: value,
      };
      listed.clear();
      if (ready.isEmpty) return;
      batch(() {
        treeChildren.value = {...treeChildren.value, ...ready};
        treeLoadingPaths.value = treeLoadingPaths.value.difference(
          ready.keys.toSet(),
        );
      });
    }

    await Future.wait([
      for (final path in paths)
        _listChildrenOrEmpty(path).then((entries) {
          listed[path] = entries;
          flushTimer ??= Timer(_flushInterval, flush);
        }),
    ]);
    flush();
    if (gen != _generation) return;
    onChildrenLoaded();
  }

  Future<List<FileEntry>> _listChildrenOrEmpty(String path) async {
    try {
      return await _listChildrenPath(path);
    } catch (e, st) {
      log.warn('navigation', 'tree child listing failed', error: e, stack: st);

      return const [];
    }
  }

  Future<List<FileEntry>> _listChildrenPath(String path) async {
    if (isTrashPath(path)) return loadTrash(path);
    if (PlatformPaths.isSmbUri(path)) {
      final uri = LocationUri.parse(path);
      if (uri.share == null || uri.share!.isEmpty) {
        return listSmbHostShares(path, uri);
      }
      final physical = await resolvePhysicalDestination(path);
      if (physical == null) return const [];
      final raw = await FileSystemService.listDirectory(physical);

      return [
        for (final e in raw)
          FileEntry.raw(
            name: e.name,
            path: '$path/${e.name}',
            realPath: e.path,
            type: e.type,
            hiddenAttr: e.hiddenAttr,
            size: e.size,
            modifiedMs: e.modifiedMs,
            createdMs: e.createdMs,
            addedMs: e.addedMs,
            mode: e.mode,
            uid: e.uid,
            gid: e.gid,
          ),
      ];
    }
    if (PlatformPaths.windowsUncServerRoot(path) case final host?) {
      return listWindowsUncShares(path, host);
    }

    return FileSystemService.listDirectory(path);
  }

  void dispose() {
    _loadDisposer?.call();
    _loadDisposer = null;
  }
}
