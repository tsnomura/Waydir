import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show Color;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:signals/signals.dart';
import '../../core/archive/archive_path.dart';
import '../../core/archive/archive_reader.dart';
import '../../core/models/file_entry.dart';
import '../../core/fs/file_sort.dart';
import '../../core/fs/file_system_service.dart';
import '../../core/fs/fs_worker_pool.dart';
import '../../core/fs/directory_watcher_service.dart';
import '../../core/fs/recursive_search.dart';
import '../../core/fs/sftp_fs.dart';
import '../../core/logging/app_logger.dart';
import '../../core/platform/platform_paths.dart';
import '../../core/platform/trash_location.dart';
import '../../core/locations/location_resolver.dart';
import '../../core/locations/location_uri.dart';
import '../../core/settings/settings_store.dart';
import '../../i18n/strings.g.dart';
import '../files/file_list_selection.dart';
import '../files/row_decorations.dart';
import '../files/scroll_link.dart';
import '../git/git_status_store.dart';
import '../operations/operation_store.dart';
import '../tags/tag_path.dart';
import '../tags/tag_store.dart';
import 'clipboard_controller.dart';
import 'filter_query.dart';
import 'folder_size_scanner.dart';
import 'item_cursor.dart';
import 'remote_resolver.dart';
import 'search_controller.dart';
import 'selection_controller.dart';

export 'clipboard_controller.dart' show ClipboardMode;

const String kPendingCreatePath = '__pending_create__';

class NavigationStore {
  final currentPath = signal('');
  final files = signal<List<FileEntry>>([]);
  final ghostFiles = signal<List<FileEntry>>(const []);
  final ghostTreeChildren = signal<Map<String, List<FileEntry>>>(const {});
  late final ghostPaths = computed<Set<String>>(
    () => {
      for (final g in ghostFiles.value) g.path,
      for (final children in ghostTreeChildren.value.values)
        for (final g in children) g.path,
    },
  );
  final showHidden = signal(false);
  final remoteThumbnails = signal(false);
  final selectedPaths = signal<Set<String>>({});
  late final cursorIndex = ItemCursor(() => _selectionFiles);
  late final anchorIndex = ItemCursor(() => _selectionFiles);
  final history = signal<List<String>>([]);
  final historyIndex = signal(0);
  final isLoading = signal(false);
  final OperationStore operationStore;
  final gitStatus = GitStatusStore();
  Future<SmbCredentials?> Function(String logical)? requestSmbCredentials;
  Future<SftpCredentials?> Function(String logical)? requestSftpCredentials;
  final loadError = signal<String?>(null);
  final trashAccessDenied = signal<bool>(false);
  final accessDenied = signal<bool>(false);
  late final RemoteResolver _remoteResolver = RemoteResolver(
    requestSmbCredentials: (logical) async {
      final request = requestSmbCredentials;

      return request == null ? null : request(logical);
    },
    requestSftpCredentials: (logical) async {
      final request = requestSftpCredentials;

      return request == null ? null : request(logical);
    },
    setLoadError: (message) => loadError.value = message,
  );
  final renamingPath = signal<String?>(null);
  final renameError = signal<String?>(null);
  final pendingCreate = signal<FileEntry?>(null);
  final fileListFocusRequest = signal(0);
  final searchExitRequest = signal(0);
  final _trashEntries = <String, TrashEntry>{};
  int _loadToken = 0;
  String? _pendingInitialSelect;
  bool _pendingSelectMarks = true;

  /// Effective sort for the current folder (per-folder, falls back to the
  /// global defaults in [SettingsStore]).
  final sortKey = signal<SortKey>(SortKey.name);
  final sortAscending = signal<bool>(true);
  final foldersFirst = signal<bool>(true);
  final sortLeader = signal<NavigationStore?>(null);
  final scrollLink = ScrollLink();

  SortKey get effectiveSortKey =>
      sortLeader.value?.sortKey.value ?? sortKey.value;
  bool get effectiveSortAscending =>
      sortLeader.value?.sortAscending.value ?? sortAscending.value;
  bool get effectiveFoldersFirst =>
      sortLeader.value?.foldersFirst.value ?? foldersFirst.value;
  final folderSizes = FolderSizeScanner();
  final sizeBars = signal(false);
  void Function()? _sizeBarsDisposer;
  final decorations = RowDecorationStore();
  final fileTags = signal<Map<String, Set<int>>>({});
  int _sortLoadToken = 0;
  Future<(SortKey, bool)>? _pendingSort;
  String? _pendingCursorAfterUp;
  void Function()? _sortDefaultsDisposer;
  void Function()? _gitStatusDisposer;
  void Function()? _fileTagsDisposer;
  void Function()? _treeLoadDisposer;

  bool get isTrashView => isTrashPath(currentPath.value);
  bool get isTagView => isTagPath(currentPath.value);
  bool get isTrashRoot => currentPath.value == kTrashPath;

  String _physical(String p) => _remoteResolver.physical(p);
  List<String> _physicalList(Iterable<String> ps) =>
      _remoteResolver.physicalList(ps);

  Future<String?> resolveForOperation(String logical) =>
      _resolvePhysicalDestination(logical);

  Future<ArchiveLocation?> _archiveLocationFor(String path) async {
    if (PlatformPaths.isSmbUri(path)) {
      final physical = await _resolvePhysicalDestination(path);
      if (physical == null) return null;

      return ArchivePath.resolve(physical);
    }

    return ArchivePath.resolve(path);
  }

  Future<String?> _resolvePhysicalDestination(String logical) =>
      _remoteResolver.resolvePhysicalDestination(logical);

  Future<ResolveResult> _resolveSmb(String logical) =>
      _remoteResolver.resolveSmb(logical);

  Future<ResolveResult> _resolveSftp(String logical) =>
      _remoteResolver.resolveSftp(logical);

  Future<List<FileEntry>> _listSmbHostShares(String logical, LocationUri uri) =>
      _remoteResolver.listSmbHostShares(logical, uri);

  Future<List<FileEntry>> _listWindowsUncShares(String path, String host) =>
      _remoteResolver.listWindowsUncShares(path, host);

  final DirectoryWatcherService _watcher = DirectoryWatcherService();

  final _folderStateCache = <String, _FolderState>{};

  final pathBarFocusRequest = signal(0);
  final renameAttempt = signal(0);
  final gridColumns = signal(1);
  late final selection = FileListSelection(
    cursorIndex: computed(() => cursorIndex.value),
    selectedPaths: selectedPaths,
  );
  final treeExpandedPaths = signal<Set<String>>({});
  final treeLoadingPaths = signal<Set<String>>({});
  final treeChildren = signal<Map<String, List<FileEntry>>>({});
  final ClipboardController _clipboardController = ClipboardController();
  late final SearchController _searchController = SearchController(
    currentPath: () => currentPath.value,
    files: () => files.value,
    showHidden: () => showHidden.value,
    isTagView: () => isTagView,
    resolvePhysicalDestination: _resolvePhysicalDestination,
    filterByTags: _filterByTags,
    cursorIndex: cursorIndex,
    anchorIndex: anchorIndex,
  );
  late final SelectionController _selectionController =
      SettingsStore.instance.keyboardScheme.value == 'upstream'
      ? UpstreamSelectionController(
          selectedPaths: selectedPaths,
          cursorIndex: cursorIndex,
          anchorIndex: anchorIndex,
          gridColumns: gridColumns,
          visibleFiles: () => _selectionFiles,
        )
      : PersonalSelectionController(
          selectedPaths: selectedPaths,
          cursorIndex: cursorIndex,
          anchorIndex: anchorIndex,
          gridColumns: gridColumns,
          visibleFiles: () => _selectionFiles,
        );

  void Function()? _showHiddenDisposer;
  void Function()? _ghostSelectionDisposer;
  void Function()? _orderHistoryDisposer;

  late final canGoBack = computed(() => historyIndex.value > 0);
  late final canGoForward = computed(
    () => historyIndex.value < history.value.length - 1,
  );

  /// Base orders used to break ties when re-sorting by a new key, so
  /// switching sort keys reads as "sort by the new key, then by whatever it
  /// was sorted by before" instead of collapsing ties back to name order.
  /// Kept separate for the normal browse list and search results so the two
  /// don't bleed into each other.
  List<FileEntry> _previousBrowseOrder = [];
  List<FileEntry> _previousSearchOrder = [];

  /// Reorders [current] to match [previous] where possible (matched by
  /// path), so entries that tie under the new sort key keep the relative
  /// order they had before this re-sort. Entries not seen before
  /// (new/renamed) keep their relative position from [current], placed after
  /// the previously-known ones.
  List<FileEntry> _reconcileOrder(
    List<FileEntry> current,
    List<FileEntry> previous,
  ) {
    if (previous.isEmpty) return current;
    final priorIndex = <String, int>{};
    for (var i = 0; i < previous.length; i++) {
      priorIndex[previous[i].path] = i;
    }
    final reordered = List<FileEntry>.of(current);
    stableSort(reordered, (a, b) {
      final ai = priorIndex[a.path];
      final bi = priorIndex[b.path];
      if (ai == null && bi == null) return 0;
      if (ai == null) return 1;
      if (bi == null) return -1;

      return ai.compareTo(bi);
    });

    return reordered;
  }

  late final visibleFiles = computed(() {
    final pending = pendingCreate.value;
    if (_showsSearchResults) {
      var results = searchResults.value;
      if (SettingsStore.instance.searchMode.value == filterSearchMode) {
        final parsed = parseFilterQuery(searchQuery.value);
        final filter = parsed.query;
        results = filter == null
            ? const []
            : _filterByTags(
                results.where((f) => filter.matches(f)).toList(),
                filter,
              );
      }
      final sorted = sortEntries(
        _reconcileOrder(results, _previousSearchOrder),
        key: effectiveSortKey,
        ascending: effectiveSortAscending,
        foldersFirst: effectiveFoldersFirst,
        naturalSort: SettingsStore.instance.naturalSort.value,
        sortFolders: SettingsStore.instance.sortFolders.value,
        folderSize: _folderSizeFor,
      );

      return pending != null ? [pending, ...sorted] : sorted;
    }
    final ghosts = ghostFiles.value;
    final base = ghosts.isEmpty ? files.value : [...files.value, ...ghosts];
    var list = showHidden.value
        ? base
        : base.where((f) => !f.isHidden).toList();
    final q = searchQuery.value.trim();
    if (searchActive.value && q.isNotEmpty) {
      if (SettingsStore.instance.searchMode.value == filterSearchMode) {
        final parsed = parseFilterQuery(q);
        final filter = parsed.query;
        if (filter != null) {
          list = _filterByTags(
            list.where((f) => filter.matches(f)).toList(),
            filter,
          );
        } else {
          list = const [];
        }
      } else {
        final matcher = SearchController.localMatcher(
          q,
          _searchController.currentSearchMode(),
        );
        if (matcher != null) {
          list = list.where((f) => matcher(f.name)).toList();
        } else {
          list = const [];
        }
      }
    }
    list = sortEntries(
      _reconcileOrder(list, _previousBrowseOrder),
      key: effectiveSortKey,
      ascending: effectiveSortAscending,
      foldersFirst: effectiveFoldersFirst,
      naturalSort: SettingsStore.instance.naturalSort.value,
      sortFolders: SettingsStore.instance.sortFolders.value,
      folderSize: _folderSizeFor,
    );

    return pending != null ? [pending, ...list] : list;
  });

  bool get showsRecursiveResults => searchActive.value && searchRecursive.value;

  bool get _showsSearchResults =>
      searchActive.value && (searchRecursive.value || searchContent.value);

  void _setupOrderHistoryEffect() {
    _orderHistoryDisposer = effect(() {
      final shown = visibleFiles.value;
      if (_showsSearchResults) {
        _previousSearchOrder = shown;
      } else {
        _previousBrowseOrder = shown;
      }
    });
  }

  late final treeRows = computed(() {
    final expanded = treeExpandedPaths.value;
    final loading = treeLoadingPaths.value;
    final children = treeChildren.value;
    final ghostChildren = ghostTreeChildren.value;
    final rows = <FileTreeRow>[];

    void append(FileEntry entry, int depth) {
      final isFolder = entry.type == FileItemType.folder;
      final path = entry.path;
      final isExpanded = isFolder && expanded.contains(path);
      rows.add(
        FileTreeRow(
          entry: entry,
          depth: depth,
          expanded: isExpanded,
          loading: loading.contains(path),
        ),
      );
      if (!isExpanded) return;
      final ghosts = ghostChildren[path];
      final loaded = children[path] ?? const <FileEntry>[];
      final rawChildren = ghosts == null ? loaded : [...loaded, ...ghosts];
      final visibleChildren = showHidden.value
          ? rawChildren
          : rawChildren.where((f) => !f.isHidden).toList();
      final sortedChildren = sortCurrent(visibleChildren);
      for (final child in sortedChildren) {
        append(child, depth + 1);
      }
    }

    for (final entry in visibleFiles.value) {
      append(entry, 0);
    }

    return rows;
  });
  late final folderCount = computed(
    () => visibleFiles.value.where((f) => f.type == FileItemType.folder).length,
  );
  late final fileCount = computed(
    () => visibleFiles.value.where((f) => f.type == FileItemType.file).length,
  );
  late final totalItems = computed(() => visibleFiles.value.length);
  late final cursorEntry = computed<FileEntry?>(() {
    // Must track tree mode's flattened rows, not the flat top-level list —
    // cursorIndex is an index into whichever one the current view mode
    // actually renders (see _selectionFiles), and every other cursor-aware
    // path (the tree's own visual highlight, SelectionController) already
    // agrees on that.
    final files = _selectionFiles;
    final idx = cursorIndex.value;
    if (idx >= 0 && idx < files.length) return files[idx];
    final sel = selectedPaths.value;
    if (sel.length == 1) {
      for (final f in files) {
        if (f.path == sel.first) return f;
      }
    }

    return null;
  });
  late final selectedCount = computed(() => selectedPaths.value.length);
  Signal<Set<String>> get clipboardPaths => _clipboardController.clipboardPaths;
  Signal<ClipboardMode?> get clipboardMode =>
      _clipboardController.clipboardMode;
  Computed<bool> get canPaste => _clipboardController.canPaste;
  Signal<bool> get searchActive => _searchController.searchActive;
  Signal<String> get searchQuery => _searchController.searchQuery;
  Signal<bool> get searchRecursive => _searchController.searchRecursive;
  Signal<bool> get searchContent => _searchController.searchContent;
  Signal<List<FileEntry>> get searchResults => _searchController.searchResults;
  Signal<bool> get isSearching => _searchController.isSearching;
  Signal<int> get searchScannedDirs => _searchController.searchScannedDirs;
  Signal<String?> get searchCurrentDir => _searchController.searchCurrentDir;
  Signal<int> get searchFocusRequest => _searchController.searchFocusRequest;
  Signal<String?> get searchPatternError =>
      _searchController.searchPatternError;

  NavigationStore({
    required this.operationStore,
    String? initialPath,
    String? initialSelect,
    String? initialCursor,
    String? tagOrigin,
  }) {
    final startPath = initialPath ?? PlatformPaths.homePath;
    currentPath.value = startPath;
    if (tagOrigin != null && isTagPath(startPath) && !isTagPath(tagOrigin)) {
      history.value = [tagOrigin, startPath];
      historyIndex.value = 1;
    } else {
      history.value = [startPath];
    }
    showHidden.value = SettingsStore.instance.showHiddenDefault.value;
    _pendingInitialSelect = initialSelect ?? initialCursor;
    _pendingSelectMarks = initialSelect != null;
    _prepareSortFor(startPath);
    loadDirectory(startPath);
    _setupShowHiddenEffect();
    _setupGhostSelectionEffect();
    _setupSortDefaultsEffect();
    _setupGitStatusEffect();
    _setupTagsEffect();
    _setupFileTagsEffect();
    _setupTreeLoadEffect();
    _setupSizeBarsEffect();
    _setupOrderHistoryEffect();
  }

  void _setupSizeBarsEffect() {
    _sizeBarsDisposer = effect(() {
      if (!sizeBars.value) return;
      final targets = _sizeScanTargets(_selectionFiles);
      if (targets.isEmpty) return;
      scheduleMicrotask(() {
        final known = folderSizes.sizes.peek();
        folderSizes.scan([
          for (final path in targets)
            if (!known.containsKey(path)) path,
        ]);
      });
    });
  }

  List<String> _sizeScanTargets(Iterable<FileEntry> entries) {
    if (isTrashView) return const [];

    return [
      for (final e in entries)
        if (e.type == FileItemType.folder &&
            !e.isGhost &&
            !PlatformPaths.isNetworkPath(e.realPath) &&
            !PlatformPaths.isSftpUri(e.realPath))
          e.realPath,
    ];
  }

  void toggleSizeBars() => sizeBars.value = !sizeBars.value;

  void _setupTreeLoadEffect() {
    _treeLoadDisposer = effect(() {
      if (SettingsStore.instance.fileViewMode.value != 'tree') return;
      final children = treeChildren.value;
      final loading = treeLoadingPaths.value;
      final missing = [
        for (final row in treeRows.value)
          if (row.expanded &&
              !row.entry.isGhost &&
              !children.containsKey(row.entry.path) &&
              !loading.contains(row.entry.path))
            row.entry.path,
      ];
      if (missing.isEmpty) return;
      scheduleMicrotask(() => _loadTreeChildrenPaths(missing));
    });
  }

  late final _tagDecorations = computed<Map<String, RowDecoration>>(() {
    final assigned = fileTags.value;
    final defs = TagStore.instance.tags.value;
    final deco = <String, RowDecoration>{};
    for (final entry in assigned.entries) {
      final colors = <Color>[];
      for (final def in defs) {
        if (entry.value.contains(def.id)) colors.add(def.color);
      }
      if (colors.isEmpty) continue;
      deco[entry.key] = RowDecoration(tint: colors.first, badgeColors: colors);
    }

    return deco;
  });

  void _setupTagsEffect() {
    decorations.addReactiveLayer(_tagDecorations);
  }

  void _setupFileTagsEffect() {
    var first = true;
    _fileTagsDisposer = effect(() {
      TagStore.instance.fileTagsRevision.value;
      if (first) {
        first = false;

        return;
      }
      unawaited(_refreshTagsForVisible());
    });
  }

  List<FileEntry> _withTreeChildren(List<FileEntry> entries) => [
    ...entries,
    for (final children in treeChildren.value.values) ...children,
  ];

  Future<void> _loadFileTags(List<FileEntry> entries) async {
    final paths = [for (final e in entries) e.path];
    final rows = await SettingsStore.instance.db.getFileTagsForPaths(paths);
    final map = <String, Set<int>>{};
    for (final row in rows) {
      (map[row.path] ??= <int>{}).add(row.tagId);
    }
    fileTags.value = map;
  }

  void _setupGitStatusEffect() {
    _gitStatusDisposer = effect(() {
      final path = currentPath.value;
      if (!PlatformPaths.isNetworkPath(path)) gitStatus.watchPath(path);
    });
  }

  void _setupSortDefaultsEffect() {
    var first = true;
    _sortDefaultsDisposer = effect(() {
      final s = SettingsStore.instance;
      s.sortKey.value;
      s.sortAscending.value;
      s.foldersFirst.value;
      if (first) {
        first = false;

        return;
      }
      _loadSortFor(currentPath.value);
    });
  }

  void _applySort(SortKey key, bool ascending, bool foldersFirstValue) {
    batch(() {
      sortKey.value = key;
      sortAscending.value = ascending;
      foldersFirst.value = foldersFirstValue;
    });
  }

  Future<(SortKey, bool)> _resolveSortFor(String path) async {
    final s = SettingsStore.instance;
    final fallback = (
      sortKeyFromString(s.sortKey.value),
      s.sortAscending.value,
    );
    if (!s.rememberFolderSort.value || !s.isLoaded) return fallback;
    try {
      final pref = await s.db.getFolderSortPref(path);
      if (pref != null) {
        return (sortKeyFromString(pref.sortKey), pref.sortAscending);
      }
    } catch (e, st) {
      log.warn('navigation', 'failed to load folder sort', error: e, stack: st);
    }

    return fallback;
  }

  Future<void> _loadSortFor(String path) async {
    final token = ++_sortLoadToken;
    final (key, ascending) = await _resolveSortFor(path);
    if (token != _sortLoadToken) return;
    _applySort(key, ascending, SettingsStore.instance.foldersFirst.value);
  }

  void _prepareSortFor(String path) {
    ++_sortLoadToken;
    _pendingSort = _resolveSortFor(path);
  }

  void _persistSort() {
    final path = currentPath.value;
    if (path.isEmpty) return;
    final s = SettingsStore.instance;
    if (!s.rememberFolderSort.value) return;
    if (!s.isLoaded) return;
    s.db
        .setFolderSortPref(
          path,
          sortKey: sortKeyToString(sortKey.value),
          sortAscending: sortAscending.value,
        )
        .catchError(
          (e, st) => log.warn(
            'navigation',
            'failed to persist folder sort',
            error: e,
            stack: st,
          ),
        );
  }

  void setSortKey(SortKey key) {
    final leader = sortLeader.value;
    if (leader != null) return leader.setSortKey(key);
    if (sortKey.value == key) return;
    sortKey.value = key;
    _persistSort();
  }

  void setSortAscending(bool ascending) {
    final leader = sortLeader.value;
    if (leader != null) return leader.setSortAscending(ascending);
    if (sortAscending.value == ascending) return;
    sortAscending.value = ascending;
    _persistSort();
  }

  /// Toggles direction when [key] is already active, otherwise switches to
  /// [key] ascending. Persists the choice for the current folder.
  void cycleSortColumn(SortKey key) {
    final leader = sortLeader.value;
    if (leader != null) return leader.cycleSortColumn(key);
    batch(() {
      if (sortKey.value == key) {
        sortAscending.value = !sortAscending.value;
      } else {
        sortKey.value = key;
        sortAscending.value = true;
      }
    });
    _persistSort();
  }

  void _setupGhostSelectionEffect() {
    _ghostSelectionDisposer = effect(() {
      final ghosts = ghostPaths.value;
      final selected = selectedPaths.value;
      if (ghosts.isEmpty || !selected.any(ghosts.contains)) return;
      scheduleMicrotask(() {
        final current = selectedPaths.value;
        final cleaned = current.difference(ghostPaths.value);
        if (cleaned.length != current.length) selectedPaths.value = cleaned;
      });
    });
  }

  void _setupShowHiddenEffect() {
    _showHiddenDisposer = effect(() {
      showHidden.value;
      if (searchActive.value &&
          (searchRecursive.value || searchContent.value)) {
        _searchController.scheduleRestart();
      }
    });
  }

  void focusPathBar() {
    pathBarFocusRequest.value = pathBarFocusRequest.value + 1;
  }

  void openSearch({bool recursive = false}) =>
      _searchController.openSearch(recursive: recursive);

  void closeSearch() => _searchController.closeSearch();

  void focusFileListFromSearch() {
    if (cursorIndex.value < 0 && navigableFiles.isNotEmpty) {
      moveCursorToStart();
    }
    searchExitRequest.value++;
  }

  void setSearchQuery(String query) => _searchController.setSearchQuery(query);

  void toggleRecursive() => _searchController.toggleRecursive();

  void toggleContent() => _searchController.toggleContent();

  void cycleSearchMode() => _searchController.cycleSearchMode();

  void setSearchMode(String mode) => _searchController.setSearchMode(mode);

  static String? validateSearchPattern(String query, SearchMode mode) =>
      SearchController.validateSearchPattern(query, mode);

  Future<void> _ensureSftpConnectedAndNavigate(
    String logical, {
    bool addToHistory = true,
    String? enteredPath,
  }) async {
    batch(() {
      isLoading.value = true;
      loadError.value = null;
    });
    final result = await _resolveSftp(logical);
    switch (result) {
      case ResolveSuccess():
        _doNavigate(
          result.physicalPath,
          addToHistory: addToHistory,
          enteredPath: enteredPath,
        );
      case ResolveError(:final message):
        batch(() {
          isLoading.value = false;
          loadError.value = message;
        });
      case ResolveUnsupported():
        batch(() {
          isLoading.value = false;
          loadError.value = t.errors.sftpNotSupported;
        });
      case ResolveAuthenticationRequired():
        batch(() {
          isLoading.value = false;
          loadError.value = t.errors.authenticationRequired;
        });
    }
  }

  Future<void> _ensureSmbMountedAndNavigate(
    String logical, {
    bool addToHistory = true,
    String? enteredPath,
  }) async {
    final uri = LocationUri.parse(logical);
    if (uri.share == null || uri.share!.isEmpty) {
      _doNavigate(
        logical,
        addToHistory: addToHistory,
        enteredPath: enteredPath,
      );

      return;
    }
    batch(() {
      isLoading.value = true;
      loadError.value = null;
    });
    final result = await _resolveSmb(logical);
    switch (result) {
      case ResolveSuccess():
        _doNavigate(
          logical,
          addToHistory: addToHistory,
          enteredPath: enteredPath,
        );
      case ResolveError(:final message):
        batch(() {
          isLoading.value = false;
          loadError.value = message;
        });
      case ResolveUnsupported():
        batch(() {
          isLoading.value = false;
          loadError.value = t.errors.smbNotSupportedOnPlatform;
        });
      case ResolveAuthenticationRequired():
        batch(() {
          isLoading.value = false;
          loadError.value = t.errors.authenticationRequired;
        });
    }
  }

  /// Synchronous resolution for inputs that don't need IO (local, UNC,
  /// trash, smb→UNC on Windows). Returns null for inputs that need async
  /// resolution (smb on Linux) or are unsupported (other schemes).
  String? _resolveForNavigationSync(String input) {
    final uri = LocationUri.parse(input);
    switch (uri.scheme) {
      case LocationScheme.smb:
        if (PlatformPaths.isWindows) {
          if (uri.port != null) {
            loadError.value = t.errors.smbPortsNotSupportedOnWindows;

            return null;
          }
          final unc = uri.toWindowsUnc();
          if (unc == null) {
            loadError.value = t.errors.invalidSmbUri;

            return null;
          }

          return unc;
        }

        return null;
      case LocationScheme.sftp:
        return null;
      case LocationScheme.other:
        loadError.value = t.errors.smbNotSupportedOnPlatform;

        return null;
      case LocationScheme.windowsUnc:
      case LocationScheme.local:
      case LocationScheme.trash:
        return input;
    }
  }

  void navigateTo(
    String path, {
    bool addToHistory = true,
    String? enteredPath,
  }) {
    if (isTagPath(path)) {
      _doNavigate(path, addToHistory: addToHistory, enteredPath: enteredPath);

      return;
    }
    final uri = LocationUri.parse(path);
    if (uri.scheme == LocationScheme.sftp) {
      _ensureSftpConnectedAndNavigate(
        path,
        addToHistory: addToHistory,
        enteredPath: enteredPath,
      );

      return;
    }
    if (uri.scheme == LocationScheme.smb && !PlatformPaths.isWindows) {
      _ensureSmbMountedAndNavigate(
        path,
        addToHistory: addToHistory,
        enteredPath: enteredPath,
      );

      return;
    }
    final resolved = _resolveForNavigationSync(path);
    if (resolved == null) return;
    _doNavigate(resolved, addToHistory: addToHistory, enteredPath: enteredPath);
  }

  void _doNavigate(
    String resolved, {
    bool addToHistory = true,
    String? enteredPath,
  }) {
    final normalized = isTrashPath(resolved) || isTagPath(resolved)
        ? resolved
        : PlatformPaths.normalize(resolved);
    final previous = currentPath.value;
    if (previous.isNotEmpty && previous != normalized) {
      _saveFolderState(previous);
    }
    closeSearch();
    folderSizes.cancelAll();
    _clearTreeState();
    if (addToHistory) {
      history.value = history.value.sublist(0, historyIndex.value + 1)
        ..add(normalized);
      historyIndex.value = history.value.length - 1;
    }
    batch(() {
      selectedPaths.value = {};
      cursorIndex.value = -1;
      anchorIndex.value = -1;
      currentPath.value = normalized;
    });
    _prepareSortFor(normalized);
    loadDirectory(normalized);
    _recordEnteredPath(enteredPath);
  }

  void _recordEnteredPath(String? path) {
    if (path == null || path.trim().isEmpty) return;
    final s = SettingsStore.instance;
    if (!s.isLoaded) return;
    s.db
        .recordRecentEnteredPath(path)
        .catchError(
          (e, st) => log.warn(
            'navigation',
            'failed to record entered path',
            error: e,
            stack: st,
          ),
        );
  }

  Future<void> saveFolderState() => _saveFolderState(currentPath.value);

  Future<void> _saveFolderState(String path) async {
    if (path.isEmpty) return;
    final s = SettingsStore.instance;
    if (!s.rememberFolderState.value) return;
    final idx = cursorIndex.value;
    final list = _vf;
    final cursorPath = (idx >= 0 && idx < list.length) ? list[idx].path : null;
    final selected = Set<String>.from(selectedPaths.value);
    final cursorRow = cursorPath == null ? null : scrollLink.cursorRowFor(path);
    final expanded = Set<String>.from(treeExpandedPaths.value);
    _folderStateCache[path] = _FolderState(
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

  void _applyPendingSelect() {
    final target = _pendingInitialSelect;
    if (target == null) return;
    _pendingInitialSelect = null;
    final marks = _pendingSelectMarks;
    _pendingSelectMarks = true;
    final list = _vf;
    final key = _norm(target);
    final idx = list.indexWhere((f) => _norm(f.path) == key);
    batch(() {
      if (marks) selectedPaths.value = {idx >= 0 ? list[idx].path : target};
      if (idx >= 0) {
        cursorIndex.value = idx;
        anchorIndex.value = idx;
      }
    });
  }

  Future<_FolderState?> _loadFolderState(String path) async {
    if (_pendingInitialSelect != null) return null;
    final s = SettingsStore.instance;
    if (!s.rememberFolderState.value) return null;
    final cached = _folderStateCache[path];
    if (cached != null || !s.isLoaded) return cached;
    try {
      final pref = await s.db.getFolderViewState(path);
      if (pref == null) return null;
      final selected = _decodePathSet(pref.selectedPaths);
      final expanded = _decodePathSet(pref.treeExpandedPaths);
      if (pref.cursorPath == null && selected.isEmpty && expanded.isEmpty) {
        return null;
      }
      final state = _FolderState(
        selectedPaths: selected,
        cursorPath: pref.cursorPath,
        cursorRow: pref.cursorViewportRow,
        treeExpanded: expanded,
      );
      _folderStateCache[path] = state;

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

  Set<String> _decodePathSet(String? raw) {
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

  bool _canRestoreInto(_FolderState? state) =>
      state != null && selectedPaths.peek().isEmpty && cursorIndex.peek() < 0;

  Future<Map<String, List<FileEntry>>> _preloadTreeToCursor(
    String folder,
    _FolderState state,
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
        _listTreeChildrenPath(path)
            .then((entries) => loaded[path] = entries)
            .catchError((Object e) => loaded[path] = const <FileEntry>[]),
    ]);

    return loaded;
  }

  void _applyFolderState(
    _FolderState? state,
    Map<String, List<FileEntry>> treeChildrenToCursor,
  ) {
    if (state == null) return;
    if (selectedPaths.value.isNotEmpty || cursorIndex.value >= 0) return;
    if (state.treeExpanded.isNotEmpty) {
      treeExpandedPaths.value = Set<String>.from(state.treeExpanded);
      if (treeChildrenToCursor.isNotEmpty) {
        treeChildren.value = {...treeChildren.value, ...treeChildrenToCursor};
      }
    }
    final list = _vf;
    if (list.isEmpty) return;
    final visiblePaths = {for (final f in list) f.path};
    final restored = state.selectedPaths.intersection(visiblePaths);
    var cursor = -1;
    final cursorPath = state.cursorPath;
    if (cursorPath != null) {
      cursor = list.indexWhere((f) => f.path == cursorPath);
    }
    if (cursor < 0 && restored.isNotEmpty) {
      cursor = list.indexWhere((f) => f.path == restored.first);
    }
    if (restored.isNotEmpty) selectedPaths.value = restored;
    if (cursor >= 0) {
      cursorIndex.value = cursor;
      anchorIndex.value = cursor;
      final row = state.cursorRow;
      if (row != null) scrollLink.requestCursorRow(currentPath.value, row);
    }
  }

  void _applyPendingCursorAfterUp() {
    final child = _pendingCursorAfterUp;
    if (child == null) return;
    _pendingCursorAfterUp = null;
    final idx = _vf.indexWhere((f) => f.path == child);
    if (idx < 0) return;
    cursorIndex.value = idx;
    anchorIndex.value = idx;
  }

  Future<bool> _publishFolder(
    List<FileEntry> entries,
    int token,
    Future<(SortKey, bool)>? pendingSort,
    Future<_FolderState?> state,
  ) async {
    final sort = pendingSort == null ? null : await pendingSort;
    final restored = await state;
    final folder = currentPath.value;
    final treeToCursor = _canRestoreInto(restored)
        ? await _preloadTreeToCursor(folder, restored!)
        : const <String, List<FileEntry>>{};
    if (token != _loadToken) return false;
    if (identical(_pendingSort, pendingSort)) _pendingSort = null;
    batch(() {
      if (sort != null) {
        _applySort(sort.$1, sort.$2, SettingsStore.instance.foldersFirst.value);
      }
      _publishEntries(entries);
      _applyFolderState(restored, treeToCursor);
      _applyPendingCursorAfterUp();
      _applyPendingSelect();
    });

    return true;
  }

  Future<bool> navigateToEnteredPath(String path) async {
    final trimmed = PlatformPaths.expandTilde(
      PlatformPaths.expandEnvVars(path.trim()),
    );
    if (trimmed.isEmpty) return false;
    final uri = LocationUri.parse(trimmed);
    if (uri.scheme == LocationScheme.sftp) {
      navigateTo(trimmed, enteredPath: trimmed);

      return true;
    }
    if (uri.scheme == LocationScheme.smb && !PlatformPaths.isWindows) {
      navigateTo(trimmed, enteredPath: trimmed);

      return true;
    }
    final resolved = _resolveForNavigationSync(trimmed);
    if (resolved == null) return true;
    final normalized = isTrashPath(resolved)
        ? resolved
        : PlatformPaths.normalize(resolved);
    if (isTrashPath(normalized)) {
      navigateTo(normalized, enteredPath: trimmed);

      return true;
    }
    if (PlatformPaths.windowsUncServerRoot(normalized) != null) {
      navigateTo(normalized, enteredPath: trimmed);

      return true;
    }

    final type = await _typeOffUiThread(normalized);
    if (type == FileSystemEntityType.directory) {
      navigateTo(normalized, enteredPath: trimmed);

      return true;
    }
    if (type == FileSystemEntityType.file ||
        type == FileSystemEntityType.link) {
      final parent = PlatformPaths.parentOf(normalized);
      if (parent.isEmpty || !await FileSystemService.isNavigable(parent)) {
        return false;
      }
      revealInFolder(normalized, enteredPath: trimmed);

      return true;
    }

    return false;
  }

  void goBack() {
    if (!canGoBack.value) return;
    historyIndex.value--;
    navigateTo(history.value[historyIndex.value], addToHistory: false);
  }

  String? get tagOrigin {
    if (!isTagView) return null;
    final entries = history.value;
    for (var i = historyIndex.value - 1; i >= 0; i--) {
      if (!isTagPath(entries[i])) return entries[i];
    }

    return null;
  }

  String get originForNewTagView =>
      isTagView ? (tagOrigin ?? currentPath.value) : currentPath.value;

  void leaveTagView() {
    if (!isTagView) return;
    final entries = history.value;
    for (var i = historyIndex.value - 1; i >= 0; i--) {
      if (isTagPath(entries[i])) continue;
      historyIndex.value = i;
      navigateTo(entries[i], addToHistory: false);

      return;
    }
    final configured = SettingsStore.instance.defaultStartingPath.value.trim();
    navigateTo(configured.isNotEmpty ? configured : PlatformPaths.homePath);
  }

  void goForward() {
    if (!canGoForward.value) return;
    historyIndex.value++;
    navigateTo(history.value[historyIndex.value], addToHistory: false);
  }

  void goUp() async {
    if (isTagView) {
      leaveTagView();

      return;
    }
    if (isTrashView) {
      if (isTrashRoot) return;
      navigateTo(trashParentOf(currentPath.value));

      return;
    }
    final cur = currentPath.value;
    if (PlatformPaths.isSmbUri(cur)) {
      final parent = PlatformPaths.parentOf(cur);
      if (parent != cur) _navigateUp(parent, cur);

      return;
    }
    final parent = PlatformPaths.parentOf(cur);
    if (parent == cur) return;
    if (PlatformPaths.windowsUncServerRoot(parent) != null ||
        await FileSystemService.isNavigable(parent)) {
      _navigateUp(parent, cur);
    }
  }

  void _navigateUp(String parent, String child) {
    _pendingCursorAfterUp = child;
    navigateTo(parent);
  }

  Future<void> refresh() => loadDirectory(currentPath.value);

  Future<void> reload() {
    if (searchActive.value && (searchRecursive.value || searchContent.value)) {
      _searchController.scheduleRestart();
    }

    return refresh();
  }

  Future<void> loadDirectory(String path) async {
    final token = ++_loadToken;
    final pendingSort = _pendingSort;
    final state = _loadFolderState(path);
    Future<DateTime?>? listedAt;
    batch(() {
      isLoading.value = true;
      trashAccessDenied.value = false;
      accessDenied.value = false;
    });
    try {
      final List<FileEntry> entries;
      if (isTagPath(path)) {
        entries = await _loadTagView(path);
      } else if (isTrashPath(path)) {
        entries = await _loadTrash(path);
      } else if (PlatformPaths.isSmbUri(path)) {
        final uri = LocationUri.parse(path);
        if (uri.share == null || uri.share!.isEmpty) {
          entries = await _listSmbHostShares(path, uri);
          if (!await _publishFolder(entries, token, pendingSort, state)) {
            return;
          }
          _watcher.stop();

          return;
        }
        var physical = LocationResolver.logicalToPhysical(path);
        if (physical == null) {
          final r = await _resolveSmb(path);
          if (r is ResolveSuccess) {
            physical = r.physicalPath;
          } else if (r is ResolveError) {
            throw FileSystemException(r.message, path);
          } else if (r is ResolveAuthenticationRequired) {
            throw FileSystemException(t.errors.authenticationRequired, path);
          }
          if (physical == null) {
            throw FileSystemException(t.errors.smbShareNotMounted, path);
          }
        }
        final raw = await FileSystemService.listDirectory(physical);
        entries = [
          for (final e in raw)
            FileEntry.raw(
              name: e.name,
              path: '$path/${e.name}',
              realPath: e.path,
              type: e.type,
              hiddenAttr: e.hiddenAttr,
              size: e.size,
              modifiedMs: e.modifiedMs,
            ),
        ];
      } else if (PlatformPaths.windowsUncServerRoot(path) case final host?) {
        entries = await _listWindowsUncShares(path, host);
        if (!await _publishFolder(entries, token, pendingSort, state)) {
          return;
        }
        _watcher.stop();

        return;
      } else {
        listedAt = _folderModified(path);
        entries = await FileSystemService.listDirectory(path);
      }
      if (!await _publishFolder(entries, token, pendingSort, state)) {
        return;
      }
      await _loadFileTags(_withTreeChildren(entries));
      if (token != _loadToken) return;
      if (isTagPath(path) ||
          isTrashPath(path) ||
          PlatformPaths.isNetworkPath(path)) {
        _watcher.stop();
      } else {
        final started = _watcher.watch(
          path,
          (changed, fullReload) => _onWatcherEvent(path, changed, fullReload),
        );
        gitStatus.watchPath(path);
        if (started && await _folderModified(path) != await listedAt) {
          if (token == _loadToken) _onExternalChange(path);
        }
      }
    } catch (e) {
      if (token != _loadToken) return;
      if (e is TrashAccessDeniedException) {
        batch(() {
          files.value = [];
          loadError.value = null;
          trashAccessDenied.value = true;
          accessDenied.value = false;
          isLoading.value = false;
        });
        _watcher.stop();

        return;
      }
      if (e is FileSystemException && await _isPermissionDenied(path)) {
        if (token != _loadToken) return;
        batch(() {
          files.value = [];
          loadError.value = null;
          trashAccessDenied.value = false;
          accessDenied.value = true;
          isLoading.value = false;
        });
        _watcher.stop();

        return;
      }
      batch(() {
        files.value = [];
        loadError.value = switch (e) {
          ArchiveReadException() => t.errors.archiveError,
          FileSystemException(:final message) =>
            message.isNotEmpty ? message : e.toString(),
          _ => e.toString(),
        };
        trashAccessDenied.value = false;
        accessDenied.value = false;
        isLoading.value = false;
      });
      _watcher.stop();
    }
  }

  static Future<DateTime?> _folderModified(String path) async {
    if (PlatformPaths.isNetworkPath(path)) return null;
    final stat = await FileStat.stat(path);

    return stat.type == FileSystemEntityType.directory ? stat.modified : null;
  }

  void _publishEntries(List<FileEntry> entries) {
    batch(() {
      files.value = entries;
      loadError.value = null;
      trashAccessDenied.value = false;
      isLoading.value = false;
    });
  }

  Future<bool> _isPermissionDenied(String path) async {
    try {
      return await Isolate.run(() => _probePermissionDenied(path));
    } catch (e, st) {
      log.warn('navigation', 'permission probe failed', error: e, stack: st);

      return false;
    }
  }

  static Future<bool> _probePermissionDenied(String path) async {
    try {
      await Directory(path).list(followLinks: false).isEmpty;

      return false;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (code == 1 || code == 13 || code == 5) return true;
      final msg = e.message.toLowerCase();

      return msg.contains('operation not permitted') ||
          msg.contains('permission denied') ||
          msg.contains('access is denied');
    }
  }

  Future<List<FileEntry>> _loadTagView(String path) async {
    final id = tagIdFromPath(path);
    if (id == null) return const [];
    final paths = await SettingsStore.instance.db.getPathsForTag(id);

    return _statTaggedPaths(paths);
  }

  static Future<FileSystemEntityType> _typeOffUiThread(String path) =>
      Isolate.run(() => FileSystemEntity.typeSync(path));

  static Future<List<FileEntry>> _statTaggedPaths(List<String> paths) =>
      Isolate.run(() {
        final out = <FileEntry>[];
        for (final p in paths) {
          try {
            final type = FileSystemEntity.typeSync(p);
            if (type == FileSystemEntityType.notFound) continue;
            out.add(
              FileEntry.fromFileSystemEntity(
                type == FileSystemEntityType.directory ? Directory(p) : File(p),
              ),
            );
          } on FileSystemException {
            continue;
          }
        }

        return out;
      });

  static bool isTaggablePath(String path) =>
      !PlatformPaths.isRemoteUri(path) &&
      !PlatformPaths.isNetworkPath(path) &&
      !FileSystemService.isInsideArchive(path);

  Future<void> toggleTag(Iterable<String> paths, int tagId) async {
    final taggable = paths.where(isTaggablePath).toList();
    if (taggable.isEmpty) return;
    final db = SettingsStore.instance.db;
    final allTagged = taggable.every(
      (p) => fileTags.value[p]?.contains(tagId) ?? false,
    );
    for (final p in taggable) {
      if (allTagged) {
        await db.removeFileTag(p, tagId);
      } else {
        await db.addFileTag(p, tagId);
      }
    }
    TagStore.instance.notifyFileTagsChanged();
  }

  Future<void> addTag(Iterable<String> paths, int tagId) async {
    final taggable = paths.where(isTaggablePath).toList();
    if (taggable.isEmpty) return;
    final db = SettingsStore.instance.db;
    for (final p in taggable) {
      await db.addFileTag(p, tagId);
    }
    TagStore.instance.notifyFileTagsChanged();
  }

  Future<void> clearTags(Iterable<String> paths) async {
    final taggable = paths.where(isTaggablePath).toList();
    if (taggable.isEmpty) return;
    final db = SettingsStore.instance.db;
    for (final p in taggable) {
      await db.clearFileTags(p);
    }
    TagStore.instance.notifyFileTagsChanged();
  }

  List<FileEntry> _filterByTags(List<FileEntry> list, FilterQuery filter) {
    if (filter.tagNames.isEmpty) return list;
    final ids = <int>{};
    for (final def in TagStore.instance.tags.value) {
      if (filter.tagNames.contains(def.name.toLowerCase())) ids.add(def.id);
    }
    if (ids.isEmpty) return const [];
    final assigned = fileTags.value;

    return list.where((f) {
      final tags = assigned[f.path];

      return tags != null && tags.any(ids.contains);
    }).toList();
  }

  Future<void> _refreshTagsForVisible() async {
    if (isTagView) {
      await refresh();

      return;
    }
    await _loadFileTags(_withTreeChildren(files.value));
  }

  Future<List<FileEntry>> _loadTrash(String path) async {
    if (path == kTrashPath) {
      final entries = await TrashRepository.instance.listRoot();
      _trashEntries.clear();
      final out = <FileEntry>[];
      for (final e in entries) {
        _trashEntries[e.virtualPath] = e;
        out.add(
          FileEntry(
            name: e.displayName,
            path: e.virtualPath,
            realPath: e.realDataPath,
            type: e.isDirectory ? FileItemType.folder : FileItemType.file,
            size: e.size,
            modified: e.deletedAt,
          ),
        );
      }

      return out;
    }
    final children = await TrashRepository.instance.listSub(path);

    return [
      for (final c in children)
        FileEntry(
          name: c.displayName,
          path: c.virtualPath,
          realPath: c.realPath,
          type: c.isDirectory ? FileItemType.folder : FileItemType.file,
          size: c.size,
          modified: c.modified,
        ),
    ];
  }

  bool get canRestoreFromTrash => TrashRepository.instance.canRestore;

  Future<void> restoreSelectedFromTrash() async {
    final entries = _selectedTrashEntries();
    if (entries.isEmpty) return;
    operationStore.enqueueTrashRestore(entries);
    _clearTrashSelection();
  }

  Future<void> deletePermanentlySelectedFromTrash() async {
    final entries = _selectedTrashEntries();
    if (entries.isEmpty) return;
    operationStore.enqueueTrashDelete(entries);
    _clearTrashSelection();
  }

  List<TrashEntry> _selectedTrashEntries() {
    if (!isTrashView) return const [];
    final entries = <TrashEntry>[];
    for (final target in targetEntries) {
      final e = _trashEntries[target.path];
      if (e != null) entries.add(e);
    }

    return entries;
  }

  void _clearTrashSelection() {
    batch(() {
      selectedPaths.value = {};
      cursorIndex.value = -1;
      anchorIndex.value = -1;
    });
  }

  void _onWatcherEvent(
    String path,
    Set<String> changed,
    bool fullReload,
  ) async {
    if (path != currentPath.value) return;
    gitStatus.watchPath(path);
    if (fullReload) {
      _onExternalChange(path);

      return;
    }
    try {
      final patched = List<FileEntry>.of(files.value);
      final byPath = {
        for (var i = 0; i < patched.length; i++) patched[i].path: i,
      };
      var mutated = false;
      for (final childPath in changed) {
        if (childPath == path) continue;
        final entry = await FsWorkerPool.instance.stat(childPath);
        if (path != currentPath.value) return;
        final existingIdx = byPath[childPath];
        if (entry == null) {
          if (existingIdx != null) {
            patched[existingIdx] = _kTombstone;
            mutated = true;
          }
        } else if (existingIdx != null) {
          patched[existingIdx] = entry;
          mutated = true;
        } else {
          patched.add(entry);
          mutated = true;
        }
      }
      if (!mutated) return;
      patched.removeWhere(identical0);
      _applyExternalChanges(sortCurrent(_dedupeByName(patched)));
    } catch (e, st) {
      log.warn('navigation', 'incremental refresh failed', error: e, stack: st);
      _onExternalChange(path);
    }
  }

  static final FileEntry _kTombstone = FileEntry.raw(
    name: '',
    path: 'waydir-tombstone-sentinel',
    type: FileItemType.file,
    size: 0,
    modifiedMs: 0,
  );

  static bool identical0(FileEntry e) => identical(e, _kTombstone);

  List<FileEntry> sortCurrent(List<FileEntry> entries) => sortEntries(
    entries,
    key: effectiveSortKey,
    ascending: effectiveSortAscending,
    foldersFirst: effectiveFoldersFirst,
    naturalSort: SettingsStore.instance.naturalSort.value,
    sortFolders: SettingsStore.instance.sortFolders.value,
    folderSize: _folderSizeFor,
  );

  bool toggleTreeCursorFolder() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final idx = cursorIndex.value;
    final rows = treeRows.value;
    if (idx < 0 || idx >= rows.length) return false;
    final entry = rows[idx].entry;
    if (entry.type != FileItemType.folder) return false;
    toggleTreeFolder(entry);

    return true;
  }

  void toggleRemoteThumbnails() =>
      remoteThumbnails.value = !remoteThumbnails.value;

  bool expandOrDescendTreeCursor() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final idx = cursorIndex.value;
    final rows = treeRows.value;
    if (idx < 0 || idx >= rows.length) return false;
    final row = rows[idx];
    if (row.entry.type != FileItemType.folder) return false;
    if (!row.expanded) {
      toggleTreeFolder(row.entry);
    } else {
      moveCursor(1);
    }

    return true;
  }

  bool collapseOrAscendTreeCursor() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final idx = cursorIndex.value;
    final rows = treeRows.value;
    if (idx < 0 || idx >= rows.length) return false;
    final row = rows[idx];
    if (row.entry.type == FileItemType.folder && row.expanded) {
      toggleTreeFolder(row.entry);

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

  void toggleTreeFolder(FileEntry entry) {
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
      _loadTreeChildren(entry);
    }
  }

  bool expandTreeLevel() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    final pending = pendingCreate.value;
    var level = -1;
    var paths = <String>[];
    for (final row in treeRows.value) {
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
    updateTreeExpansion(expand: paths);

    return true;
  }

  bool collapseTree() {
    if (SettingsStore.instance.fileViewMode.value != 'tree') return false;
    if (treeExpandedPaths.value.isEmpty) return false;
    final rows = treeRows.value;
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

  void updateTreeExpansion({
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

  void _clearTreeState() {
    treeExpandedPaths.value = {};
    treeLoadingPaths.value = {};
    treeChildren.value = {};
  }

  Future<void> refreshTreePath(String path) async {
    if (!treeChildren.value.containsKey(path) &&
        !treeExpandedPaths.value.contains(path)) {
      return;
    }
    await _loadTreeChildrenPath(path);
  }

  Future<void> _loadTreeChildren(FileEntry entry) =>
      _loadTreeChildrenPath(entry.path);

  Future<void> _loadTreeChildrenPath(String path) =>
      _loadTreeChildrenPaths([path]);

  Future<void> _loadTreeChildrenPaths(List<String> requested) async {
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
        _listTreeChildrenOrEmpty(path).then((entries) {
          listed[path] = entries;
          flushTimer ??= Timer(_treeFlushInterval, flush);
        }),
    ]);
    flush();
    if (!isTagView) unawaited(_loadFileTags(_withTreeChildren(files.value)));
  }

  static const _treeFlushInterval = Duration(milliseconds: 100);

  Future<List<FileEntry>> _listTreeChildrenOrEmpty(String path) async {
    try {
      return await _listTreeChildrenPath(path);
    } catch (e, st) {
      log.warn('navigation', 'tree child listing failed', error: e, stack: st);

      return const [];
    }
  }

  Future<List<FileEntry>> _listTreeChildrenPath(String path) async {
    if (isTrashPath(path)) return _loadTrash(path);
    if (PlatformPaths.isSmbUri(path)) {
      final uri = LocationUri.parse(path);
      if (uri.share == null || uri.share!.isEmpty) {
        return _listSmbHostShares(path, uri);
      }
      final physical = await _resolvePhysicalDestination(path);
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
      return _listWindowsUncShares(path, host);
    }

    return FileSystemService.listDirectory(path);
  }

  int? _folderSizeFor(FileEntry entry) =>
      folderSizes.sizes.value[entry.realPath];

  void computeSelectedFolderSizes() {
    if (isTrashView) return;
    final entries = _vf;
    final sel = selectedPaths.value;
    final targets = <String>[];
    void consider(FileEntry e) => targets.addAll(_sizeScanTargets([e]));

    if (sel.isEmpty) {
      final idx = cursorIndex.value;
      if (idx >= 0 && idx < entries.length) consider(entries[idx]);
    } else {
      for (final e in entries) {
        if (sel.contains(e.path)) consider(e);
      }
    }
    if (targets.isEmpty) return;
    folderSizes.scan(targets);
  }

  static List<FileEntry> _dedupeByName(List<FileEntry> entries) {
    final seen = <String>{};
    final out = <FileEntry>[];
    for (final e in entries) {
      final name = PlatformPaths.fileName(e.path);
      final key = PlatformPaths.isWindows ? name.toLowerCase() : name;
      if (seen.add(key)) out.add(e);
    }

    return out;
  }

  void _onExternalChange(String path) async {
    if (path != currentPath.value) return;
    try {
      final entries = await FileSystemService.listDirectory(path);
      if (path != currentPath.value) return;
      _applyExternalChanges(entries);
    } catch (e, st) {
      log.warn('navigation', 'external refresh failed', error: e, stack: st);
    }
  }

  @visibleForTesting
  void debugApplyExternalChanges(List<FileEntry> newEntries) =>
      _applyExternalChanges(newEntries);

  void _applyExternalChanges(List<FileEntry> newEntries) {
    final newPaths = newEntries.map((e) => e.path).toSet();
    final filteredSelected = selectedPaths.value
        .where(newPaths.contains)
        .toSet();

    batch(() {
      files.value = newEntries;
      selectedPaths.value = filteredSelected;
    });
  }

  void startRename() {
    if (isTrashView) return;
    final entries = targetEntries;
    if (entries.length != 1) return;
    renamingPath.value = entries.first.path;
  }

  void startCreate({FileItemType type = FileItemType.folder}) {
    if (isTrashView) return;
    batch(() {
      pendingCreate.value = FileEntry(
        name: '',
        path: kPendingCreatePath,
        type: type,
        size: 0,
        modified: DateTime.now(),
      );
      renamingPath.value = kPendingCreatePath;
      renameError.value = null;
    });
  }

  void cancelRename() {
    batch(() {
      renamingPath.value = null;
      renameError.value = null;
      pendingCreate.value = null;
    });
    fileListFocusRequest.value++;
  }

  void commitRename(String newName) async {
    final oldPath = renamingPath.value;
    if (oldPath == null) return;

    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      cancelRename();

      return;
    }

    if (oldPath == kPendingCreatePath) {
      _commitCreate(trimmed);

      return;
    }

    final renameLoc = await _archiveLocationFor(oldPath);
    if (renameLoc != null && !renameLoc.isRoot) {
      operationStore.enqueueArchiveEdit(
        archivePath: renameLoc.archivePath,
        displayDir: currentPath.value,
        renameFromInner: renameLoc.innerPath,
        renameToName: trimmed,
      );
      batch(() {
        renamingPath.value = null;
        renameError.value = null;
      });

      return;
    }

    final isSmbRename = PlatformPaths.isSmbUri(oldPath);
    if (PlatformPaths.isSftpUri(oldPath)) {
      await _commitSftpRename(oldPath, trimmed);

      return;
    }
    final physicalOld = _physical(oldPath);
    final result = await FileSystemService.renameAsync(physicalOld, trimmed);

    switch (result) {
      case RenameSuccess(:final newPath):
        final logicalNew = isSmbRename
            ? '${PlatformPaths.parentOf(oldPath)}/$trimmed'
            : newPath;
        batch(() {
          renamingPath.value = null;
          renameError.value = null;
          selectedPaths.value = {logicalNew};
        });
        await SettingsStore.instance.db.moveFileTags(oldPath, logicalNew);
        if (searchActive.value && searchRecursive.value) {
          final updated = searchResults.value.map((e) {
            if (e.path != oldPath) return e;

            return FileEntry(
              name: PlatformPaths.fileName(logicalNew),
              path: logicalNew,
              type: e.type,
              size: e.size,
              modified: e.modified,
            );
          }).toList();
          searchResults.value = updated;
          final idx = updated.indexWhere((f) => f.path == logicalNew);
          if (idx >= 0) {
            cursorIndex.value = idx;
            anchorIndex.value = idx;
          }
        } else {
          await refresh();
          final idx = _vf.indexWhere((f) => f.path == logicalNew);
          if (idx >= 0) {
            cursorIndex.value = idx;
            anchorIndex.value = idx;
          }
        }
        fileListFocusRequest.value++;
      case RenameAlreadyExists():
        renameError.value = t.toast.renameAlreadyExists(name: trimmed);
        renameAttempt.value = renameAttempt.value + 1;
      case RenameError(:final message):
        renameError.value = t.toast.renameError(message: message);
        renameAttempt.value = renameAttempt.value + 1;
      case RenameInvalidName():
        renameError.value = t.toast.renameInvalidName;
        renameAttempt.value = renameAttempt.value + 1;
      case RenameNoChange():
        batch(() {
          renamingPath.value = null;
          renameError.value = null;
        });
    }
  }

  Future<void> _commitSftpRename(String oldPath, String newName) async {
    if (!PlatformPaths.isValidFileName(newName)) {
      renameError.value = t.toast.renameInvalidName;
      renameAttempt.value = renameAttempt.value + 1;

      return;
    }
    if (PlatformPaths.fileName(oldPath) == newName) {
      batch(() {
        renamingPath.value = null;
        renameError.value = null;
      });

      return;
    }
    final parent = PlatformPaths.parentOf(oldPath);
    final newPath = '$parent/$newName';
    final fs = const SftpFs();
    if (await fs.exists(newPath)) {
      renameError.value = t.toast.renameAlreadyExists(name: newName);
      renameAttempt.value = renameAttempt.value + 1;

      return;
    }
    try {
      await fs.rename(oldPath, newPath);
    } catch (e) {
      renameError.value = t.toast.renameError(message: e.toString());
      renameAttempt.value = renameAttempt.value + 1;

      return;
    }
    batch(() {
      renamingPath.value = null;
      renameError.value = null;
      selectedPaths.value = {newPath};
    });
    await refresh();
    final idx = _vf.indexWhere((f) => f.path == newPath);
    if (idx >= 0) {
      cursorIndex.value = idx;
      anchorIndex.value = idx;
    }
  }

  Future<MultiRenameOutcome> multiRename(
    List<({String path, String newName})> renames, {
    MultiRenameProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (renames.isEmpty) return const MultiRenameOutcome.empty();
    if (isTrashView) {
      return MultiRenameOutcome(
        succeeded: 0,
        invalid: 0,
        collision: 0,
        other: renames.length,
        blocked: true,
      );
    }
    var processed = 0;
    final total = renames.length;
    var cancelled = false;

    bool shouldStop() {
      cancelled = cancelled || (isCancelled?.call() ?? false);

      return cancelled;
    }

    void report(String currentName) {
      if (total <= 0) return;
      processed++;
      if (processed > total) processed = total;
      onProgress?.call(processed, total, currentName);
    }

    final localOrSmb = <({String path, String newName})>[];
    final sftp = <({String path, String newName})>[];
    final archive = <({ArchiveLocation loc, String oldPath, String newName})>[];

    for (final r in renames) {
      if (shouldStop()) break;
      final loc = await _archiveLocationFor(r.path);
      if (loc != null && !loc.isRoot) {
        archive.add((loc: loc, oldPath: r.path, newName: r.newName));
      } else if (PlatformPaths.isSftpUri(r.path)) {
        sftp.add(r);
      } else {
        localOrSmb.add(r);
      }
    }

    final acc = _MutableOutcome();
    await _multiRenameLocal(localOrSmb, acc, report, shouldStop);
    if (!shouldStop()) {
      await _multiRenameSftp(sftp, acc, report, shouldStop);
    }
    if (!shouldStop()) {
      _multiRenameArchive(archive, acc, report, shouldStop);
    }

    batch(() {
      renamingPath.value = null;
      renameError.value = null;
    });
    await refresh();
    if (acc.succeeded > 0) {
      final visiblePaths = _vf.map((f) => f.path).toSet();
      final remaining = selectedPaths.value.intersection(visiblePaths);
      batch(() {
        selectedPaths.value = remaining;
        if (remaining.isEmpty) {
          cursorIndex.value = -1;
          anchorIndex.value = -1;
        }
      });
    }

    return acc.freeze();
  }

  Future<void> _multiRenameLocal(
    List<({String path, String newName})> renames,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) async {
    if (renames.isEmpty) return;

    final ops = <_LocalRenameOp>[];
    for (final r in renames) {
      if (shouldStop()) return;
      final physicalOld = _physical(r.path);
      final dir = PlatformPaths.parentOf(physicalOld);
      final physicalNew = '$dir${PlatformPaths.separator}${r.newName}';
      if (!PlatformPaths.isValidFileName(r.newName)) {
        acc.invalid++;
        report(r.newName);
        continue;
      }
      if (physicalOld == physicalNew) {
        report(r.newName);
        continue;
      }
      ops.add(
        _LocalRenameOp(
          physicalOld: physicalOld,
          physicalNew: physicalNew,
          newName: r.newName,
        ),
      );
    }

    if (ops.isEmpty) return;

    final sources = ops.map((o) => _norm(o.physicalOld)).toSet();
    final targetsExist = await FileSystemService.pathsExist([
      for (final op in ops) op.physicalNew,
    ]);
    final filtered = <_LocalRenameOp>[];
    for (var i = 0; i < ops.length; i++) {
      if (shouldStop()) return;
      final op = ops[i];
      if (targetsExist[i] && !sources.contains(_norm(op.physicalNew))) {
        acc.collision++;
        report(op.newName);
        continue;
      }
      filtered.add(op);
    }

    final needsTwoPhase = filtered.any(
      (o) => sources.contains(_norm(o.physicalNew)),
    );

    if (needsTwoPhase) {
      await _applyTwoPhase(filtered, acc, report, shouldStop);
    } else {
      for (final op in filtered) {
        if (shouldStop()) return;
        await _applyDirect(op, acc);
        report(op.newName);
      }
    }
  }

  Future<void> _applyDirect(_LocalRenameOp op, _MutableOutcome acc) async {
    final r = await FileSystemService.renameAsync(op.physicalOld, op.newName);
    switch (r) {
      case RenameSuccess():
        acc.succeeded++;
      case RenameAlreadyExists():
        acc.collision++;
      case RenameInvalidName():
        acc.invalid++;
      case RenameError():
        acc.other++;
      case RenameNoChange():
        break;
    }
  }

  Future<void> _applyTwoPhase(
    List<_LocalRenameOp> ops,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final staged = <({String tempPath, String finalName})>[];
    for (var i = 0; i < ops.length; i++) {
      if (shouldStop()) return;
      final op = ops[i];
      final tempName = '.waydir-rename-$stamp-$i.tmp';
      final dir = PlatformPaths.parentOf(op.physicalOld);
      final tempPath = '$dir${PlatformPaths.separator}$tempName';
      final r = await FileSystemService.renameAsync(op.physicalOld, tempName);
      if (r is RenameSuccess) {
        staged.add((tempPath: tempPath, finalName: op.newName));
      } else {
        switch (r) {
          case RenameAlreadyExists():
            acc.collision++;
          case RenameInvalidName():
            acc.invalid++;
          case RenameError():
            acc.other++;
          default:
            acc.other++;
        }
        report(op.newName);
      }
    }
    for (final s in staged) {
      if (shouldStop()) return;
      final r = await FileSystemService.renameAsync(s.tempPath, s.finalName);
      if (r is RenameSuccess) {
        acc.succeeded++;
      } else {
        acc.other++;
      }
      report(s.finalName);
    }
  }

  Future<void> _multiRenameSftp(
    List<({String path, String newName})> renames,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) async {
    if (renames.isEmpty) return;
    final fs = const SftpFs();

    final ops = <_SftpRenameOp>[];
    for (final r in renames) {
      if (shouldStop()) return;
      if (!PlatformPaths.isValidFileName(r.newName)) {
        acc.invalid++;
        report(r.newName);
        continue;
      }
      final parent = PlatformPaths.parentOf(r.path);
      final newPath = '$parent/${r.newName}';
      if (r.path == newPath) {
        report(r.newName);
        continue;
      }
      ops.add(_SftpRenameOp(oldPath: r.path, newPath: newPath));
    }

    final sources = ops.map((o) => o.oldPath).toSet();
    final filtered = <_SftpRenameOp>[];
    for (final op in ops) {
      if (shouldStop()) return;
      if (sources.contains(op.newPath)) {
        filtered.add(op);
        continue;
      }
      if (await fs.exists(op.newPath)) {
        acc.collision++;
        report(PlatformPaths.fileName(op.newPath));
        continue;
      }
      filtered.add(op);
    }

    final needsTwoPhase = filtered.any((o) => sources.contains(o.newPath));
    if (!needsTwoPhase) {
      for (final op in filtered) {
        if (shouldStop()) return;
        try {
          await fs.rename(op.oldPath, op.newPath);
          acc.succeeded++;
        } catch (e, st) {
          log.warn('navigation', 'rename failed', error: e, stack: st);
          acc.other++;
        }
        report(PlatformPaths.fileName(op.newPath));
      }

      return;
    }

    final stamp = DateTime.now().millisecondsSinceEpoch;
    final staged = <({String tempPath, String finalPath})>[];
    for (var i = 0; i < filtered.length; i++) {
      if (shouldStop()) return;
      final op = filtered[i];
      final tempPath =
          '${PlatformPaths.parentOf(op.oldPath)}/.waydir-rename-$stamp-$i.tmp';
      try {
        await fs.rename(op.oldPath, tempPath);
        staged.add((tempPath: tempPath, finalPath: op.newPath));
      } catch (e, st) {
        log.warn('navigation', 'rename staging failed', error: e, stack: st);
        acc.other++;
        report(PlatformPaths.fileName(op.newPath));
      }
    }
    for (final s in staged) {
      if (shouldStop()) return;
      try {
        await fs.rename(s.tempPath, s.finalPath);
        acc.succeeded++;
      } catch (e, st) {
        log.warn(
          'navigation',
          'rename finalization failed',
          error: e,
          stack: st,
        );
        acc.other++;
      }
      report(PlatformPaths.fileName(s.finalPath));
    }
  }

  void _multiRenameArchive(
    List<({ArchiveLocation loc, String oldPath, String newName})> renames,
    _MutableOutcome acc,
    void Function(String currentName) report,
    bool Function() shouldStop,
  ) {
    for (final r in renames) {
      if (shouldStop()) return;
      if (!PlatformPaths.isValidFileName(r.newName)) {
        acc.invalid++;
        report(r.newName);
        continue;
      }
      operationStore.enqueueArchiveEdit(
        archivePath: r.loc.archivePath,
        displayDir: currentPath.value,
        renameFromInner: r.loc.innerPath,
        renameToName: r.newName,
      );
      acc.succeeded++;
      report(r.newName);
    }
  }

  String _norm(String path) =>
      PlatformPaths.isWindows ? path.toLowerCase() : path;

  Future<void> _commitCreate(String name) async {
    final pending = pendingCreate.value;
    if (pending == null) return;
    if (!PlatformPaths.isValidFileName(name)) {
      renameError.value = t.toast.renameInvalidName;
      renameAttempt.value = renameAttempt.value + 1;

      return;
    }
    final dir = currentPath.value;
    final physicalDir = _physical(dir);
    final physicalNewPath = PlatformPaths.join(physicalDir, name);
    final logicalNewPath = PlatformPaths.isSmbUri(dir)
        ? '$dir/$name'
        : physicalNewPath;
    final exists = PlatformPaths.isSftpUri(physicalNewPath)
        ? await FsWorkerPool.instance.stat(physicalNewPath) != null
        : (await FileSystemService.pathsExist([physicalNewPath])).single;
    if (exists) {
      renameError.value = t.toast.renameAlreadyExists(name: name);
      renameAttempt.value = renameAttempt.value + 1;

      return;
    }
    try {
      await FileSystemService.createDirectory(physicalNewPath);
    } catch (e) {
      renameError.value = t.toast.renameError(message: e.toString());
      renameAttempt.value = renameAttempt.value + 1;

      return;
    }
    batch(() {
      pendingCreate.value = null;
      renamingPath.value = null;
      renameError.value = null;
    });
    await refresh();
    final idx = _vf.indexWhere((f) => f.path == logicalNewPath);
    if (idx >= 0) {
      batch(() {
        selectedPaths.value = {logicalNewPath};
        cursorIndex.value = idx;
        anchorIndex.value = idx;
      });
    }
    fileListFocusRequest.value++;
  }

  Future<bool> focusPath(String path) async {
    await refresh();
    final key = _norm(path);
    final idx = _vf.indexWhere(
      (f) => _norm(f.path) == key || _norm(f.realPath) == key,
    );
    if (idx < 0) return false;
    batch(() {
      cursorIndex.value = idx;
      anchorIndex.value = idx;
    });
    fileListFocusRequest.value++;

    return true;
  }

  void dispose() {
    unawaited(saveFolderState());
    _showHiddenDisposer?.call();
    _showHiddenDisposer = null;
    _ghostSelectionDisposer?.call();
    _ghostSelectionDisposer = null;
    _orderHistoryDisposer?.call();
    _orderHistoryDisposer = null;
    _sortDefaultsDisposer?.call();
    _sortDefaultsDisposer = null;
    _gitStatusDisposer?.call();
    _gitStatusDisposer = null;
    _fileTagsDisposer?.call();
    _fileTagsDisposer = null;
    _treeLoadDisposer?.call();
    _treeLoadDisposer = null;
    _sizeBarsDisposer?.call();
    _sizeBarsDisposer = null;
    _tagDecorations.dispose();
    gitStatus.dispose();
    _searchController.dispose();
    _watcher.dispose();
    folderSizes.dispose();
    decorations.dispose();
  }

  List<FileEntry> get _selectionFiles =>
      SettingsStore.instance.fileViewMode.value == 'tree'
      ? [for (final row in treeRows.value) row.entry]
      : visibleFiles.value;

  List<FileEntry> get _vf => _selectionFiles;

  List<FileEntry> get navigableFiles => _selectionFiles;

  void onSelect(FileSelectionEvent event) =>
      _selectionController.onSelect(event);

  void revealInFolder(String path, {String? enteredPath}) {
    final parent = PlatformPaths.parentOf(path);
    if (parent.isEmpty) return;
    closeSearch();
    navigateTo(parent, enteredPath: enteredPath);
    selectedPaths.value = {path};
  }

  /// Moves the cursor and selection to [entry] in the file list. When the entry
  /// lives in the current folder it is focused in place; otherwise its parent
  /// folder is opened and the entry is selected once the listing loads.
  void focusEntry(FileEntry entry) {
    final parent = PlatformPaths.parentOf(entry.path);
    if (parent.isEmpty) return;
    if (parent == currentPath.value) {
      closeSearch();
      final idx = _vf.indexWhere((f) => f.path == entry.path);
      if (idx < 0) return;
      batch(() {
        selectedPaths.value = {entry.path};
        cursorIndex.value = idx;
        anchorIndex.value = idx;
      });
    } else {
      _pendingInitialSelect = entry.path;
      navigateTo(parent);
    }
    fileListFocusRequest.value++;
  }

  void placeCursorOn(String path) {
    if (searchActive.value) closeSearch();
    if (!isLoading.value) {
      final key = _norm(path);
      final idx = _vf.indexWhere(
        (f) => _norm(f.path) == key || _norm(f.realPath) == key,
      );
      if (idx >= 0) {
        batch(() {
          cursorIndex.value = idx;
          anchorIndex.value = idx;
        });

        return;
      }
    }
    _pendingInitialSelect = path;
    _pendingSelectMarks = false;
    if (!isLoading.value) unawaited(refresh());
  }

  void moveCursorToPath(String path) {
    final files = _vf;
    final current = cursorIndex.value;
    if (current >= 0 && current < files.length && files[current].path == path) {
      return;
    }
    final idx = files.indexWhere((f) => f.path == path);
    if (idx >= 0) cursorIndex.value = idx;
  }

  void onOpen(FileEntry entry) => unawaited(_openEntry(entry));

  static Future<bool> Function(FileEntry entry)? openInterceptor;

  Future<void> _openEntry(FileEntry entry) async {
    if (entry.isGhost) return;
    final intercept = openInterceptor;
    if (intercept != null && await intercept(entry)) return;
    if (entry.type == FileItemType.folder) {
      if (PlatformPaths.isWindows &&
          currentPath.value == kTrashPath &&
          isTrashPath(entry.path)) {
        return;
      }
      navigateTo(entry.path);

      return;
    }
    final loc = await _archiveLocationFor(entry.path);
    if (loc != null) {
      if (loc.isRoot) {
        navigateTo(entry.path);
      } else {
        await FileSystemService.openArchiveEntry(loc);
      }

      return;
    }
    FileSystemService.openWithDefaultApp(entry.realPath);
  }

  void openSelected() {
    FileEntry? entry;
    if (cursorIndex.value >= 0 && cursorIndex.value < _vf.length) {
      entry = _vf[cursorIndex.value];
    } else if (selectedPaths.value.length == 1) {
      for (final file in _vf) {
        if (file.path == selectedPaths.value.first) {
          entry = file;
          break;
        }
      }
    }
    if (entry == null) return;
    unawaited(_openEntry(entry));
  }

  void selectAll() => _selectionController.selectAll();

  List<String> selectedNamesForFile() =>
      _selectionController.selectedNamesForFile();

  int selectNamesFromFile(Iterable<String> names) =>
      _selectionController.selectNamesFromFile(names);

  int selectByPattern(String pattern) =>
      _selectionController.selectByPattern(pattern);

  void deselectAll() => _selectionController.deselectAll();

  void invertSelection() => _selectionController.invertSelection();

  void toggleSelectAndAdvance() =>
      _selectionController.toggleSelectAndAdvance();

  void markCursorAndAdvance() => _selectionController.markCursorAndAdvance();

  void unmarkCursorAndAdvance() =>
      _selectionController.unmarkCursorAndAdvance();

  void onBackgroundTap() => deselectAll();

  void onRectSelect(Set<String> paths, {bool additive = false}) =>
      _selectionController.onRectSelect(paths, additive: additive);

  List<FileEntry> get selectedEntries => _selectionController.selectedEntries;

  List<FileEntry>? _targetOverride;

  List<FileEntry> get targetEntries {
    final override = _targetOverride;
    if (override != null) return override;
    final marked = selectedEntries;
    if (marked.isNotEmpty) return marked;
    final cursor = cursorEntry.value;

    return cursor != null && !cursor.isGhost ? [cursor] : const [];
  }

  bool get marksExcludeCursor {
    if (_targetOverride != null || selectedEntries.isEmpty) return false;
    final cursor = cursorEntry.value;

    return cursor != null &&
        !cursor.isGhost &&
        !selectedPaths.value.contains(cursor.path);
  }

  void setTargetOverride(List<FileEntry>? entries) {
    _targetOverride = entries;
  }

  void deleteSelected({bool? toTrash, List<FileEntry>? targets}) async {
    if (isTrashView) return;
    final entries = targets ?? targetEntries;
    if (entries.isEmpty) return;
    final paths = entries.map((e) => e.realPath).toList();
    final removed = {for (final e in entries) e.path};
    batch(() {
      selectedPaths.value = selectedPaths.value.difference(removed);
      anchorIndex.value = -1;
    });
    final archiveLoc = await _archiveLocationFor(currentPath.value);
    if (archiveLoc != null) {
      final inner = <String>[];
      for (final e in entries) {
        final loc = await _archiveLocationFor(e.path);
        if (loc != null && !loc.isRoot) inner.add(loc.innerPath);
      }
      operationStore.enqueueArchiveEdit(
        archivePath: archiveLoc.archivePath,
        displayDir: currentPath.value,
        deleteInner: inner,
      );

      return;
    }
    final hasNetworkPath = entries.any(
      (entry) => PlatformPaths.isNetworkPath(entry.realPath),
    );
    final useTrash = !hasNetworkPath && (toTrash ?? false);
    if (useTrash) {
      operationStore.enqueueTrash(paths);
    } else {
      operationStore.enqueueDelete(paths);
    }
  }

  void copySelectedPaths() {
    _clipboardController.copySelectedPaths({
      for (final e in targetEntries) e.path,
    });
  }

  void onContextMenu(FileSelectionEvent event) =>
      _selectionController.onContextMenu(event);

  void copySelected() async {
    if (isTrashView) return;
    await _clipboardController.copyEntries(targetEntries);
  }

  void cutSelected() async {
    if (isTrashView) return;
    await _clipboardController.cutEntries(targetEntries);
  }

  Future<void> dropFiles(
    List<String> sourcePaths,
    String destination, {
    bool move = false,
  }) async {
    if (isTagPath(destination)) {
      final id = tagIdFromPath(destination);
      if (id != null) await addTag(sourcePaths, id);

      return;
    }
    if (isTrashPath(destination)) return;
    final sep = PlatformPaths.isSftpUri(destination)
        ? '/'
        : PlatformPaths.separator;
    final filtered = sourcePaths.where((s) {
      final parent = PlatformPaths.parentOf(s);
      if (parent == destination) return false;
      if (destination == s) return false;
      if (destination.startsWith('$s$sep')) return false;

      return true;
    }).toList();
    if (filtered.isEmpty) return;
    final archiveLoc = await _archiveLocationFor(destination);
    if (archiveLoc != null) {
      operationStore.enqueueArchiveEdit(
        archivePath: archiveLoc.archivePath,
        displayDir: destination,
        addSources: _physicalList(filtered),
        addInner: archiveLoc.innerPath,
      );

      return;
    }
    final physicalDest = await _resolvePhysicalDestination(destination);
    if (physicalDest == null) return;
    final physicalSources = _physicalList(filtered);
    if (move) {
      operationStore.enqueueMove(physicalSources, physicalDest);
    } else {
      operationStore.enqueueCopy(physicalSources, physicalDest);
    }
  }

  Future<bool> hasPasteableFiles() async {
    return _clipboardController.hasPasteableFiles(isTrashView: isTrashView);
  }

  void paste() async {
    if (isTrashView) return;
    if (isTagView) {
      final id = tagIdFromPath(currentPath.value);
      if (id == null) return;
      final paths = await _clipboardController.readAvailablePaths();
      if (paths.isNotEmpty) await addTag(paths, id);

      return;
    }
    final paste = await _clipboardController.readPastePayload();
    final paths = paste.paths;
    if (paths.isEmpty) return;

    final sep = PlatformPaths.isSftpUri(currentPath.value)
        ? '/'
        : PlatformPaths.separator;
    final filteredPaths = paths.where((s) {
      final parent = PlatformPaths.parentOf(s);
      if (parent == currentPath.value) return false;
      if (currentPath.value == s) return false;
      if (currentPath.value.startsWith('$s$sep')) {
        return false;
      }

      return true;
    }).toList();

    if (filteredPaths.isEmpty) {
      if (paste.isCut && paste.samePaths) {
        _clipboardController.clearInternal(mode: ClipboardMode.copy);
      }

      return;
    }

    final archiveLoc = await _archiveLocationFor(currentPath.value);
    if (archiveLoc != null) {
      operationStore.enqueueArchiveEdit(
        archivePath: archiveLoc.archivePath,
        displayDir: currentPath.value,
        addSources: filteredPaths,
        addInner: archiveLoc.innerPath,
      );
      if (paste.isCut && paste.samePaths) {
        _clipboardController.clearInternal();
      }

      return;
    }

    final physicalDest = await _resolvePhysicalDestination(currentPath.value);
    if (physicalDest == null) return;
    if (paste.isCut) {
      operationStore.enqueueMove(filteredPaths, physicalDest);
      if (paste.samePaths) {
        _clipboardController.clearInternal();
      }
    } else {
      operationStore.enqueueCopy(filteredPaths, physicalDest);
    }
  }

  void jumpToIndex(int index) => _selectionController.jumpToIndex(index);

  void setPageRows(int rows) => _selectionController.setPageRows(rows);

  void setGridColumns(int columns) {
    if (columns > 0) gridColumns.value = columns;
  }

  void moveCursorHorizontally(int delta, {bool isRepeat = false}) =>
      _selectionController.moveCursorHorizontally(delta, isRepeat: isRepeat);

  void moveCursor(int delta, {bool isRepeat = false}) =>
      _selectionController.moveCursor(delta, isRepeat: isRepeat);

  void moveCursorByPage(int dir, {bool isRepeat = false}) =>
      _selectionController.moveCursorByPage(dir, isRepeat: isRepeat);

  void moveCursorToStart({bool isRepeat = false}) =>
      _selectionController.moveCursorToStart(isRepeat: isRepeat);

  void moveCursorToEnd({bool isRepeat = false}) =>
      _selectionController.moveCursorToEnd(isRepeat: isRepeat);
}

class _FolderState {
  final Set<String> selectedPaths;
  final String? cursorPath;
  final double? cursorRow;
  final Set<String> treeExpanded;

  _FolderState({
    required this.selectedPaths,
    required this.cursorPath,
    this.cursorRow,
    this.treeExpanded = const {},
  });
}

class MultiRenameOutcome {
  final int succeeded;
  final int invalid;
  final int collision;
  final int other;
  final bool blocked;

  const MultiRenameOutcome({
    required this.succeeded,
    required this.invalid,
    required this.collision,
    required this.other,
    this.blocked = false,
  });

  const MultiRenameOutcome.empty()
    : succeeded = 0,
      invalid = 0,
      collision = 0,
      other = 0,
      blocked = false;

  int get failed => invalid + collision + other;
  int get total => succeeded + failed;
}

typedef MultiRenameProgressCallback =
    void Function(int processed, int total, String currentName);

class _MutableOutcome {
  int succeeded = 0;
  int invalid = 0;
  int collision = 0;
  int other = 0;

  MultiRenameOutcome freeze() => MultiRenameOutcome(
    succeeded: succeeded,
    invalid: invalid,
    collision: collision,
    other: other,
  );
}

class _LocalRenameOp {
  final String physicalOld;
  final String physicalNew;
  final String newName;

  const _LocalRenameOp({
    required this.physicalOld,
    required this.physicalNew,
    required this.newName,
  });
}

class _SftpRenameOp {
  final String oldPath;
  final String newPath;

  const _SftpRenameOp({required this.oldPath, required this.newPath});
}
