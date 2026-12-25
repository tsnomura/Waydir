import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:waydir/ui/icons/distro_icons.dart';
import 'package:waydir/ui/icons/waydir_icons.dart';
import 'package:signals/signals_flutter.dart';
import '../../core/database/app_database.dart';
import '../../core/fs/sftp_session_manager.dart';
import '../../core/logging/app_logger.dart';
import 'bookmark_store.dart';
import 'copy_path_menu.dart';
import 'navigation_store.dart';
import 'sidebar_store.dart';
import '../drives/drive_store.dart';
import '../drives/drive_model.dart';
import '../containers/container_store.dart';
import '../containers/wsl_distribution.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/theme/app_text_styles.dart';
import '../../ui/dialogs/password_dialog.dart';
import '../../ui/dialogs/rename_dialog.dart';
import '../../ui/dialogs/sftp_credentials_dialog.dart';
import '../../ui/overlays/context_menu.dart';
import '../../core/models/file_entry.dart';
import '../../core/platform/platform_paths.dart';
import '../../core/platform/trash_location.dart';
import '../../core/settings/settings_store.dart';
import '../../core/terminal/display_path.dart';
import '../quick_look/quick_look.dart';
import '../../i18n/strings.g.dart';
import '../../ui/dialogs/connect_to_server_dialog.dart';
import '../../core/locations/location_resolver.dart';
import '../../core/locations/location_uri.dart';
import '../operations/operation_store.dart';
import 'sidebar/sidebar_chrome.dart';
import 'sidebar/sidebar_edit_section.dart';
import 'sidebar/sidebar_item_row.dart';
import 'sidebar/sidebar_models.dart';
import '../tags/tag_edit_dialog.dart';
import '../tags/tag_path.dart';
import '../tags/tag_store.dart';

/// Lets the shell ask the [Sidebar] to grab keyboard focus (e.g. right after
/// Ctrl+B expands it) without holding a reference to its state.
class SidebarKeyboardFocus {
  SidebarKeyboardFocus._();

  static final request = signal(0);

  static void requestFocus() => request.value++;
}

class Sidebar extends StatefulWidget {
  final NavigationStore store;
  final OperationStore operationStore;
  final void Function(String path)? onOpenInNewTab;
  final void Function(String path)? onOpenOtherPaneNewTab;
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;

  const Sidebar({
    super.key,
    required this.store,
    required this.operationStore,
    this.onOpenInNewTab,
    this.onOpenOtherPaneNewTab,
    this.collapsed = false,
    this.onToggleCollapsed,
  });

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  late final List<SidebarItem> _favorites;
  late final Future<SmbCredentials?> Function(String logical)
  _credentialsRequester;
  late final Future<SftpCredentials?> Function(String logical)
  _sftpCredentialsRequester;
  final _bookmarkStore = BookmarkStore.instance;
  final _scrollController = ScrollController();
  final _keyboardFocusNode = FocusNode(debugLabel: 'sidebar-keyboard');
  List<SidebarEntry> _flatEntries = [];
  int _cursorIndex = 0;
  void Function()? _disposeFocusRequestEffect;
  bool _skipNextFocusRequest = true;

  @override
  void initState() {
    super.initState();
    _credentialsRequester = _requestSmbCredentials;
    _sftpCredentialsRequester = _requestSftpCredentials;
    _keyboardFocusNode.addListener(() {
      if (mounted) setState(() {});
    });
    _disposeFocusRequestEffect = effect(() {
      SidebarKeyboardFocus.request.value;
      if (_skipNextFocusRequest) {
        _skipNextFocusRequest = false;

        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _keyboardFocusNode.requestFocus();
      });
    });
    final h = PlatformPaths.homePath;
    _favorites = [
      SidebarItem(t.sidebar.home, WaydirIconsRegular.house, h, key: 'home'),
      SidebarItem(
        t.sidebar.desktop,
        WaydirIconsRegular.desktop,
        PlatformPaths.desktopPath,
        key: 'desktop',
      ),
      SidebarItem(
        t.sidebar.documents,
        WaydirIconsRegular.notebook,
        PlatformPaths.documentsPath,
        key: 'documents',
      ),
      SidebarItem(
        t.sidebar.downloads,
        WaydirIconsRegular.downloadSimple,
        PlatformPaths.downloadsPath,
        key: 'downloads',
      ),
      SidebarItem(
        t.sidebar.pictures,
        WaydirIconsRegular.image,
        PlatformPaths.picturesPath,
        key: 'pictures',
      ),
      SidebarItem(
        t.sidebar.music,
        WaydirIconsRegular.musicNote,
        PlatformPaths.musicPath,
        key: 'music',
      ),
      SidebarItem(
        t.sidebar.videos,
        WaydirIconsRegular.videoCamera,
        PlatformPaths.videosPath,
        key: 'videos',
      ),
      if (PlatformPaths.canOpenTrash)
        SidebarItem(
          t.sidebar.trash,
          WaydirIconsRegular.trashSimple,
          kTrashPath,
          key: 'trash',
        ),
    ];
    final trashDir = PlatformPaths.trashPath;
    if (trashDir != null) {
      try {
        Directory(trashDir).createSync(recursive: true);
      } catch (e, st) {
        log.warn(
          'navigation',
          'failed to create trash directory',
          error: e,
          stack: st,
        );
      }
    }
    _bookmarkStore.load();
    widget.store.requestSmbCredentials = _credentialsRequester;
    widget.store.requestSftpCredentials = _sftpCredentialsRequester;
    SftpSessionManager.credentialsRequester = _sftpCredentialsRequester;
  }

  @override
  void didUpdateWidget(covariant Sidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      if (oldWidget.store.requestSmbCredentials == _credentialsRequester) {
        oldWidget.store.requestSmbCredentials = null;
      }
      widget.store.requestSmbCredentials = _credentialsRequester;
      if (oldWidget.store.requestSftpCredentials == _sftpCredentialsRequester) {
        oldWidget.store.requestSftpCredentials = null;
      }
      widget.store.requestSftpCredentials = _sftpCredentialsRequester;
      SftpSessionManager.credentialsRequester = _sftpCredentialsRequester;
    }
  }

  @override
  void dispose() {
    if (widget.store.requestSmbCredentials == _credentialsRequester) {
      widget.store.requestSmbCredentials = null;
    }
    if (widget.store.requestSftpCredentials == _sftpCredentialsRequester) {
      widget.store.requestSftpCredentials = null;
    }
    if (SftpSessionManager.credentialsRequester == _sftpCredentialsRequester) {
      SftpSessionManager.credentialsRequester = null;
    }
    _disposeFocusRequestEffect?.call();
    _keyboardFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<SmbCredentials?> _requestSmbCredentials(String logical) async {
    final uri = LocationUri.parse(logical);
    final result = await showSmbCredentialsDialog(
      context,
      title: uri.displayLabel,
      username: uri.username,
    );
    if (result == null) return null;

    return SmbCredentials(username: result.username, password: result.password);
  }

  Future<SftpCredentials?> _requestSftpCredentials(String logical) async {
    final uri = LocationUri.parse(logical);

    return showSftpCredentialsDialog(
      context,
      title: uri.displayLabel,
      username: uri.username,
    );
  }

  Future<void> _renameBookmark(Bookmark bookmark) async {
    final label = await showRenameDialog(
      context,
      title: t.menu.rename,
      icon: WaydirIconsRegular.pencilSimple,
      initialValue: bookmark.label,
    );
    if (label != null && label != bookmark.label) {
      await _bookmarkStore.rename(bookmark, label);
    }
  }

  void _showBookmarkMenu(Bookmark bookmark, Offset position) {
    showContextMenu(
      context: context,
      position: position,
      items: [
        ContextMenuItem(
          icon: WaydirIconsRegular.folderOpen,
          label: t.menu.open,
          action: 'open',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openInNewTab,
          action: 'open_in_new_tab',
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.pencilSimple,
          label: t.menu.rename,
          action: 'rename',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.trash,
          label: t.menu.removeBookmark,
          action: 'remove',
          danger: true,
        ),
      ],
      onSelect: (action) {
        switch (action) {
          case 'open':
            widget.store.navigateTo(bookmark.path);
          case 'open_in_new_tab':
            widget.onOpenInNewTab?.call(bookmark.path);
          case 'copy_path':
            _copyPath(bookmark.path);
          case 'rename':
            _renameBookmark(bookmark);
          case 'remove':
            _bookmarkStore.remove(bookmark);
        }
      },
    );
  }

  void _copyPath(String path, {bool alternate = false}) {
    final text = alternate
        ? DisplayPath.formatAlternate(path)
        : DisplayPath.format(path);
    unawaited(Clipboard.setData(ClipboardData(text: text)));
  }

  void _showProperties(String path) {
    final dir = Directory(path);
    if (!dir.existsSync()) return;
    final name = PlatformPaths.fileName(path);
    final entry = FileEntry(
      name: name.isEmpty ? path : name,
      path: path,
      type: FileItemType.folder,
      size: 0,
      modified: dir.statSync().modified,
    );
    unawaited(
      showQuickLook(
        context: context,
        store: widget.store,
        explicitEntry: entry,
      ),
    );
  }

  void _showFolderMenu(String path, Offset position, {required bool isTrash}) {
    final items = <ContextMenuItem>[
      ContextMenuItem(
        icon: WaydirIconsRegular.folderOpen,
        label: t.menu.open,
        action: 'open',
      ),
      if (widget.onOpenInNewTab != null)
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openInNewTab,
          action: 'open_in_new_tab',
        ),
      if (!isTrash) ...[
        ContextMenuItem.divider,
        ...copyPathMenuItems(path),
        ContextMenuItem(
          icon: WaydirIconsRegular.bookmarkSimple,
          label: t.menu.addBookmark,
          action: 'add_bookmark',
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.info,
          label: t.menu.properties,
          action: 'properties',
        ),
      ],
    ];
    showContextMenu(
      context: context,
      position: position,
      items: items,
      onSelect: (action) {
        switch (action) {
          case 'open':
            widget.store.navigateTo(path);
          case 'open_in_new_tab':
            widget.onOpenInNewTab?.call(path);
          case 'copy_path':
            _copyPath(path);
          case 'copy_path_alternate':
            _copyPath(path, alternate: true);
          case 'add_bookmark':
            unawaited(_bookmarkStore.addPath(path));
          case 'properties':
            _showProperties(path);
        }
      },
    );
  }

  void _showDriveMenu(Drive drive, String path, Offset position) {
    final isMounted = drive.isMounted;
    final canUnmount = isMounted && drive.id != '/' && drive.isRemovable;
    final items = <ContextMenuItem>[
      ContextMenuItem(
        icon: WaydirIconsRegular.folderOpen,
        label: t.menu.open,
        action: 'open',
      ),
      if (isMounted && widget.onOpenInNewTab != null)
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openInNewTab,
          action: 'open_in_new_tab',
        ),
      if (isMounted) ...[
        ContextMenuItem.divider,
        ...copyPathMenuItems(path),
        ContextMenuItem(
          icon: WaydirIconsRegular.bookmarkSimple,
          label: t.menu.addBookmark,
          action: 'add_bookmark',
        ),
      ],
      if (canUnmount)
        ContextMenuItem(
          icon: WaydirIconsRegular.eject,
          label: t.menu.eject,
          action: 'eject',
        ),
      if (isMounted) ...[
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.info,
          label: t.menu.properties,
          action: 'properties',
        ),
      ],
    ];
    showContextMenu(
      context: context,
      position: position,
      items: items,
      onSelect: (action) {
        switch (action) {
          case 'open':
            unawaited(_onDriveTap(drive, path, openInNewTab: false));
          case 'open_in_new_tab':
            widget.onOpenInNewTab?.call(path);
          case 'copy_path':
            _copyPath(path);
          case 'copy_path_alternate':
            _copyPath(path, alternate: true);
          case 'add_bookmark':
            unawaited(_bookmarkStore.addPath(path));
          case 'eject':
            unawaited(_unmountDrive(drive));
          case 'properties':
            _showProperties(path);
        }
      },
    );
  }

  void _showNetworkMenu(
    String path,
    Offset position, {
    required bool canDisconnect,
  }) {
    final items = <ContextMenuItem>[
      ContextMenuItem(
        icon: WaydirIconsRegular.folderOpen,
        label: t.menu.open,
        action: 'open',
      ),
      if (widget.onOpenInNewTab != null)
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openInNewTab,
          action: 'open_in_new_tab',
        ),
      ContextMenuItem.divider,
      ...copyPathMenuItems(path),
      ContextMenuItem(
        icon: WaydirIconsRegular.bookmarkSimple,
        label: t.menu.addBookmark,
        action: 'add_bookmark',
      ),
      if (canDisconnect) ...[
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.eject,
          label: t.menu.disconnect,
          action: 'disconnect',
          danger: true,
        ),
      ],
    ];
    showContextMenu(
      context: context,
      position: position,
      items: items,
      onSelect: (action) {
        switch (action) {
          case 'open':
            widget.store.navigateTo(path);
          case 'open_in_new_tab':
            widget.onOpenInNewTab?.call(path);
          case 'copy_path':
            _copyPath(path);
          case 'copy_path_alternate':
            _copyPath(path, alternate: true);
          case 'add_bookmark':
            unawaited(_bookmarkStore.addLocation(path));
          case 'disconnect':
            unawaited(_unmountLocation(path));
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.bgSidebar,
      child: Column(
        children: [
          SignalBuilder(
            builder: (context) => SidebarHeader(
              collapsed: widget.collapsed,
              editing: !widget.collapsed && SidebarStore.instance.editing.value,
              onToggle: widget.onToggleCollapsed,
              onToggleEdit: widget.collapsed
                  ? null
                  : SidebarStore.instance.toggleEditing,
            ),
          ),
          Expanded(
            child: Focus(
              focusNode: _keyboardFocusNode,
              onKeyEvent: _handleKeyEvent,
              child: SidebarDropTarget(
                onDropBookmark: _bookmarkStore.addPath,
                child: SignalBuilder(builder: _buildBody),
              ),
            ),
          ),
          SidebarFooter(
            operationStore: widget.operationStore,
            collapsed: widget.collapsed,
            onConnect: () async {
              final ctrl = HardwareKeyboard.instance.isControlPressed;
              final shift = HardwareKeyboard.instance.isShiftPressed;
              final uri = await openConnectToServer(context);
              if (uri == null) return;
              if (shift && widget.onOpenOtherPaneNewTab != null) {
                widget.onOpenOtherPaneNewTab!(uri);

                return;
              }
              final openInNewTab = ctrl
                  ? !SettingsStore.instance.sidebarOpenInNewTab.value
                  : SettingsStore.instance.sidebarOpenInNewTab.value;
              if (openInNewTab && widget.onOpenInNewTab != null) {
                widget.onOpenInNewTab!(uri);
              } else {
                widget.store.navigateTo(uri);
              }
            },
          ),
        ],
      ),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_flatEntries.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _cursorIndex = (_cursorIndex + 1).clamp(0, _flatEntries.length - 1);
      });

      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _cursorIndex = (_cursorIndex - 1).clamp(0, _flatEntries.length - 1);
      });

      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final index = _cursorIndex.clamp(0, _flatEntries.length - 1);
      _activateEntry(
        _flatEntries[index],
        ctrl: HardwareKeyboard.instance.isControlPressed,
        shift: HardwareKeyboard.instance.isShiftPressed,
      );

      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _activateEntry(
    SidebarEntry entry, {
    bool ctrl = false,
    bool shift = false,
  }) {
    final opensInTabs = entry.isMounted || entry.opensWhenUnmounted;
    if (opensInTabs && shift && entry.onOpenOtherPaneNewTab != null) {
      entry.onOpenOtherPaneNewTab!();

      return;
    }
    final defaultNewTab = SettingsStore.instance.sidebarOpenInNewTab.value;
    final openInNewTab = ctrl ? !defaultNewTab : defaultNewTab;
    if (opensInTabs && openInNewTab && entry.onMiddleTap != null) {
      entry.onMiddleTap!();

      return;
    }
    entry.onTap(entry.item.path);
  }

  Widget _buildBody(BuildContext context) {
    final store = SidebarStore.instance;
    final editing = !widget.collapsed && store.editing.value;
    final collapsed = widget.collapsed;
    final openInNewTabByDefault =
        SettingsStore.instance.sidebarOpenInNewTab.value;

    final currentPath = widget.store.currentPath.value;
    final currentDrives = driveStore.drives.value;
    final distributions = containerStore.distributions.value;
    final bookmarks = _bookmarkStore.bookmarks.value;
    final bookmarkMounted = _bookmarkStore.mounted.value;
    final tags = TagStore.instance.tags.value;

    final sectionOrder = store.sectionOrder.value;
    store.hiddenSections.value;
    store.collapsedSections.value;
    store.itemOrder.value;
    store.hiddenItems.value;

    final networkDrives = currentDrives.where((d) => d.isNetwork).toList();
    final devices = currentDrives.where((d) => !d.isNetwork).toList();
    final isUnix = PlatformPaths.isLinux || PlatformPaths.isMacOS;
    if (isUnix && !devices.any((d) => d.mountPoint == '/')) {
      devices.insert(
        0,
        Drive(
          id: '/',
          label: t.sidebar.root,
          isRemovable: false,
          mountPoint: '/',
        ),
      );
    }
    final networkLocations = LocationResolver.mountedLocations();

    final byId = <String, SidebarSection>{
      sidebarSectionFavorites: SidebarSection(
        id: sidebarSectionFavorites,
        title: t.sidebar.places,
        entries: _favoriteEntries(currentPath),
      ),
      sidebarSectionDevices: SidebarSection(
        id: sidebarSectionDevices,
        title: t.sidebar.devices,
        entries: _deviceEntries(devices, currentPath),
      ),
      sidebarSectionContainers: SidebarSection(
        id: sidebarSectionContainers,
        title: t.sidebar.containers,
        entries: _containerEntries(distributions, currentPath),
      ),
      sidebarSectionNetwork: SidebarSection(
        id: sidebarSectionNetwork,
        title: t.sidebar.network,
        entries: _networkEntries(networkDrives, networkLocations, currentPath),
      ),
      sidebarSectionTags: SidebarSection(
        id: sidebarSectionTags,
        title: t.sidebar.tags,
        entries: _tagEntries(tags, currentPath),
      ),
      sidebarSectionBookmarks: SidebarSection(
        id: sidebarSectionBookmarks,
        title: t.sidebar.bookmarks,
        entries: _bookmarkEntries(bookmarks, currentPath, bookmarkMounted),
      ),
    };
    final ordered = [
      for (final id in sectionOrder)
        if (byId.containsKey(id)) byId[id]!,
    ];
    if (editing) _clearFlatEntries();

    return Padding(
      padding: const EdgeInsets.only(
        left: sidebarGutter,
        right: sidebarExpandedRightGutter,
      ),
      child: Scrollbar(
        controller: _scrollController,
        child: editing
            ? _buildEditList(ordered)
            : _buildNormalList(
                ordered,
                collapsed,
                openInNewTabByDefault: openInNewTabByDefault,
              ),
      ),
    );
  }

  void _clearFlatEntries() {
    _flatEntries = [];
    _cursorIndex = 0;
  }

  bool _sectionAlwaysShown(String id) =>
      id != sidebarSectionNetwork && id != sidebarSectionContainers;

  Widget _buildNormalList(
    List<SidebarSection> sections,
    bool collapsed, {
    required bool openInNewTabByDefault,
  }) {
    final store = SidebarStore.instance;
    final children = <Widget>[];
    final flat = <SidebarEntry>[];
    var first = true;
    for (final section in sections) {
      if (store.isSectionHidden(section.id)) continue;
      final visible = section.entries
          .where((e) => !store.isItemHidden(section.id, e.key))
          .toList();
      if (!_sectionAlwaysShown(section.id) && visible.isEmpty) continue;

      final sectionCollapsed =
          !collapsed && store.isSectionCollapsed(section.id);
      if (collapsed) {
        if (first) {
          children.add(const SizedBox(height: 6));
        } else {
          children.add(const SectionRailDivider());
        }
      } else {
        if (!first) children.add(const SizedBox(height: sidebarSectionGap));
        children.add(
          SidebarSectionHeader(
            title: section.title,
            collapsed: sectionCollapsed,
            onToggle: () =>
                store.setSectionCollapsed(section.id, !sectionCollapsed),
          ),
        );
      }
      first = false;

      if (sectionCollapsed) continue;

      for (final entry in visible) {
        flat.add(entry);
        children.add(
          _rowFor(
            entry,
            collapsed,
            flat.length - 1,
            openInNewTabByDefault: openInNewTabByDefault,
          ),
        );
      }
      if (section.id == sidebarSectionBookmarks &&
          visible.isEmpty &&
          !collapsed) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              sidebarRowPadH,
              2,
              sidebarRowPadH,
              8,
            ),
            child: Text(
              t.sidebar.dropBookmark,
              overflow: TextOverflow.ellipsis,
              style: context.txt.caption.copyWith(color: AppColors.fgMuted),
            ),
          ),
        );
      }
      if (section.id == sidebarSectionTags && visible.isEmpty && !collapsed) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              sidebarRowPadH,
              2,
              sidebarRowPadH,
              8,
            ),
            child: Text(
              t.sidebar.noTags,
              overflow: TextOverflow.ellipsis,
              style: context.txt.caption.copyWith(color: AppColors.fgMuted),
            ),
          ),
        );
      }
    }

    children.add(const SizedBox(height: 12));

    _flatEntries = flat;
    _cursorIndex = flat.isEmpty ? 0 : _cursorIndex.clamp(0, flat.length - 1);

    return ListView(
      controller: _scrollController,
      padding: EdgeInsets.only(bottom: collapsed ? 6 : sidebarSectionGap),
      children: children,
    );
  }

  Widget _rowFor(
    SidebarEntry entry,
    bool collapsed,
    int index, {
    required bool openInNewTabByDefault,
  }) {
    return SidebarItemRow(
      item: entry.item,
      isSelected: entry.isSelected,
      isKeyboardCursor: _keyboardFocusNode.hasFocus && index == _cursorIndex,
      isMounted: entry.isMounted,
      opensWhenUnmounted: entry.opensWhenUnmounted,
      space: entry.space,
      collapsed: collapsed,
      openInNewTabByDefault: openInNewTabByDefault,
      tooltip: entry.tooltip,
      onTap: entry.onTap,
      onMiddleTap: entry.onMiddleTap,
      onOpenOtherPaneNewTab: entry.onOpenOtherPaneNewTab,
      onDropFiles: entry.onDropFiles ?? (paths, {bool move = false}) {},
      isTagTarget: entry.isTagTarget,
      onUnmount: entry.onUnmount,
      onContextMenu: entry.onContextMenu,
    );
  }

  Widget _buildEditList(List<SidebarSection> sections) {
    return ReorderableListView.builder(
      scrollController: _scrollController,
      padding: const EdgeInsets.symmetric(vertical: 6),
      buildDefaultDragHandles: false,
      itemCount: sections.length,
      onReorderItem: (oldIndex, newIndex) =>
          SidebarStore.instance.reorderSections(oldIndex, newIndex),
      itemBuilder: (context, index) {
        final section = sections[index];

        return SidebarEditSection(
          key: ValueKey('section:${section.id}'),
          section: section,
          sectionIndex: index,
          onReorderItem: (oldI, newI) => _reorderItems(section, oldI, newI),
        );
      },
    );
  }

  void _reorderItems(SidebarSection section, int oldIndex, int newIndex) {
    if (section.id == sidebarSectionBookmarks) {
      _bookmarkStore.reorder(oldIndex, newIndex);

      return;
    }
    if (section.id == sidebarSectionTags) {
      final ids = section.entries
          .map((e) => e.key)
          .where((k) => k.startsWith('tag:'))
          .map((k) => int.parse(k.substring(4)))
          .toList();
      if (oldIndex < 0 || oldIndex >= ids.length) return;
      var to = newIndex;
      if (to < 0) to = 0;
      if (to > ids.length - 1) to = ids.length - 1;
      if (to == oldIndex) return;
      final moved = ids.removeAt(oldIndex);
      ids.insert(to, moved);
      TagStore.instance.reorder(ids);

      return;
    }
    SidebarStore.instance.reorderItems(
      section.id,
      oldIndex,
      newIndex,
      section.entries.map((e) => e.key).toList(),
    );
  }

  List<SidebarEntry> _favoriteEntries(String currentPath) {
    final entries = _favorites.map((item) {
      final isRecycleBin = isTrashPath(item.path);

      return SidebarEntry(
        key: item.key!,
        item: item,
        isSelected: isRecycleBin
            ? isTrashPath(currentPath)
            : currentPath == item.path,
        isMounted: !isRecycleBin,
        opensWhenUnmounted: isRecycleBin,
        onTap: widget.store.navigateTo,
        onMiddleTap: widget.onOpenInNewTab != null
            ? () => widget.onOpenInNewTab!(item.path)
            : null,
        onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null
            ? () => widget.onOpenOtherPaneNewTab!(item.path)
            : null,
        onDropFiles: (paths, {bool move = false}) {
          if (isRecycleBin) {
            widget.operationStore.enqueueTrash(paths);

            return;
          }
          widget.store.dropFiles(paths, item.path, move: move);
        },
        onContextMenu: (position) =>
            _showFolderMenu(item.path, position, isTrash: isRecycleBin),
      );
    }).toList();

    return SidebarStore.instance.orderItems(
      sidebarSectionFavorites,
      entries,
      (e) => e.key,
    );
  }

  List<SidebarEntry> _deviceEntries(List<Drive> devices, String currentPath) {
    final entries = devices.map((drive) {
      final path = drive.mountPoint ?? drive.id;
      final isMounted = drive.isMounted;
      final label = drive.id == '/' ? t.sidebar.root : drive.label;
      final canUnmount = isMounted && drive.id != '/' && drive.isRemovable;

      return SidebarEntry(
        key: drive.id,
        item: SidebarItem(
          label,
          drive.isRemovable
              ? WaydirIconsRegular.usb
              : WaydirIconsRegular.hardDrive,
          path,
        ),
        isSelected: currentPath == path,
        isMounted: isMounted,
        space: isMounted ? drive.space : null,
        onTap: (p) => _onDriveTap(drive, p),
        onMiddleTap: widget.onOpenInNewTab != null && isMounted
            ? () => widget.onOpenInNewTab!(path)
            : null,
        onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null && isMounted
            ? () => widget.onOpenOtherPaneNewTab!(path)
            : null,
        onDropFiles: (paths, {bool move = false}) {
          if (isMounted) widget.store.dropFiles(paths, path, move: move);
        },
        onUnmount: canUnmount ? () => _unmountDrive(drive) : null,
        onContextMenu: (position) => _showDriveMenu(drive, path, position),
      );
    }).toList();

    return SidebarStore.instance.orderItems(
      sidebarSectionDevices,
      entries,
      (e) => e.key,
    );
  }

  List<SidebarEntry> _containerEntries(
    List<WslDistribution> distributions,
    String currentPath,
  ) {
    final entries = distributions.map((dist) {
      final path = dist.uncPath;

      return SidebarEntry(
        key: 'wsl:${dist.name}',
        item: SidebarItem(
          dist.name,
          distroIconFor(dist.name),
          path,
          iconColor: distroColorFor(dist.name),
        ),
        isSelected: currentPath == path || currentPath.startsWith(path),
        isMounted: dist.isRunning,
        opensWhenUnmounted: true,
        tooltip: dist.isRunning
            ? '${dist.name}\n${t.sidebar.containerRunning}'
            : dist.name,
        onTap: widget.store.navigateTo,
        onMiddleTap: widget.onOpenInNewTab != null
            ? () => widget.onOpenInNewTab!(path)
            : null,
        onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null
            ? () => widget.onOpenOtherPaneNewTab!(path)
            : null,
        onDropFiles: (paths, {bool move = false}) =>
            widget.store.dropFiles(paths, path, move: move),
      );
    }).toList();

    return SidebarStore.instance.orderItems(
      sidebarSectionContainers,
      entries,
      (e) => e.key,
    );
  }

  List<SidebarEntry> _networkEntries(
    List<Drive> drives,
    List<String> locations,
    String currentPath,
  ) {
    final entries = <SidebarEntry>[];
    for (final drive in drives) {
      final path = drive.mountPoint ?? drive.id;
      entries.add(
        SidebarEntry(
          key: 'drive:${drive.id}',
          item: SidebarItem(
            drive.label,
            WaydirIconsRegular.treeStructure,
            path,
          ),
          isSelected: currentPath == path || currentPath.startsWith(path),
          tooltip: drive.remoteTarget == null
              ? drive.label
              : '${drive.label}\n${drive.remoteTarget}',
          onTap: widget.store.navigateTo,
          onMiddleTap: widget.onOpenInNewTab != null
              ? () => widget.onOpenInNewTab!(path)
              : null,
          onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null
              ? () => widget.onOpenOtherPaneNewTab!(path)
              : null,
          onDropFiles: (paths, {bool move = false}) =>
              widget.store.dropFiles(paths, path, move: move),
          onContextMenu: (position) =>
              _showNetworkMenu(path, position, canDisconnect: false),
        ),
      );
    }
    for (final path in locations) {
      final uri = LocationUri.parse(path);
      entries.add(
        SidebarEntry(
          key: 'loc:$path',
          item: SidebarItem(
            uri.displayLabel,
            WaydirIconsRegular.treeStructure,
            path,
          ),
          isSelected: currentPath == path || currentPath.startsWith('$path/'),
          tooltip: uri.displayLabel == path
              ? uri.displayLabel
              : '${uri.displayLabel}\n$path',
          onTap: widget.store.navigateTo,
          onMiddleTap: widget.onOpenInNewTab != null
              ? () => widget.onOpenInNewTab!(path)
              : null,
          onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null
              ? () => widget.onOpenOtherPaneNewTab!(path)
              : null,
          onDropFiles: (paths, {bool move = false}) =>
              widget.store.dropFiles(paths, path, move: move),
          onUnmount: () => _unmountLocation(path),
          onContextMenu: (position) =>
              _showNetworkMenu(path, position, canDisconnect: true),
        ),
      );
    }

    return SidebarStore.instance.orderItems(
      sidebarSectionNetwork,
      entries,
      (e) => e.key,
    );
  }

  List<SidebarEntry> _bookmarkEntries(
    List<Bookmark> bookmarks,
    String currentPath,
    Map<String, bool> mounted,
  ) {
    return bookmarks.map((bookmark) {
      final uri = LocationUri.parse(bookmark.path);
      final icon = uri.isNetwork
          ? WaydirIconsRegular.treeStructure
          : WaydirIconsRegular.bookmarkSimple;
      final isMounted = !uri.isLocal || (mounted[bookmark.path] ?? true);

      return SidebarEntry(
        key: 'bookmark:${bookmark.id}',
        item: SidebarItem(bookmark.label, icon, bookmark.path),
        isSelected: currentPath == bookmark.path,
        isMounted: isMounted,
        onTap: widget.store.navigateTo,
        onMiddleTap: widget.onOpenInNewTab != null
            ? () => widget.onOpenInNewTab!(bookmark.path)
            : null,
        onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null
            ? () => widget.onOpenOtherPaneNewTab!(bookmark.path)
            : null,
        onDropFiles: (paths, {bool move = false}) =>
            widget.store.dropFiles(paths, bookmark.path, move: move),
        onContextMenu: (position) => _showBookmarkMenu(bookmark, position),
      );
    }).toList();
  }

  List<SidebarEntry> _tagEntries(List<TagDef> tags, String currentPath) {
    return tags.map((tag) {
      final path = tagPathFor(tag.id);

      return SidebarEntry(
        key: 'tag:${tag.id}',
        item: SidebarItem(
          tag.name,
          WaydirIconsRegular.bookmarkSimple,
          path,
          leading: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: tag.color, shape: BoxShape.circle),
          ),
        ),
        isSelected: currentPath == path,
        onTap: (target) => currentPath == target
            ? widget.store.leaveTagView()
            : widget.store.navigateTo(target),
        onMiddleTap: widget.onOpenInNewTab != null
            ? () => widget.onOpenInNewTab!(path)
            : null,
        onOpenOtherPaneNewTab: widget.onOpenOtherPaneNewTab != null
            ? () => widget.onOpenOtherPaneNewTab!(path)
            : null,
        onDropFiles: (paths, {bool move = false}) =>
            widget.store.addTag(paths, tag.id),
        isTagTarget: true,
        onContextMenu: (position) => _showTagMenu(tag, position),
      );
    }).toList();
  }

  void _showTagMenu(TagDef tag, Offset position) {
    final path = tagPathFor(tag.id);
    showContextMenu(
      context: context,
      position: position,
      items: [
        ContextMenuItem(
          icon: WaydirIconsRegular.folderOpen,
          label: t.menu.open,
          action: 'open',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openInNewTab,
          action: 'open_in_new_tab',
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.pencilSimple,
          label: t.tags.editTag,
          action: 'edit',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.trash,
          label: t.tags.deleteTag,
          action: 'delete',
          danger: true,
        ),
      ],
      onSelect: (action) async {
        switch (action) {
          case 'open':
            widget.store.navigateTo(path);
          case 'open_in_new_tab':
            widget.onOpenInNewTab?.call(path);
          case 'edit':
            await showTagEditDialog(context, existing: tag);
          case 'delete':
            await TagStore.instance.deleteTag(tag.id);
            if (widget.store.currentPath.value == path) {
              widget.store.navigateTo(PlatformPaths.homePath);
            }
        }
      },
    );
  }

  Future<void> _onDriveTap(
    Drive drive,
    String path, {
    bool? openInNewTab,
  }) async {
    final inNewTab =
        openInNewTab ??
        (HardwareKeyboard.instance.isControlPressed
            ? !SettingsStore.instance.sidebarOpenInNewTab.value
            : SettingsStore.instance.sidebarOpenInNewTab.value);
    if (drive.isMounted) {
      if (inNewTab && widget.onOpenInNewTab != null) {
        widget.onOpenInNewTab!(path);
      } else {
        widget.store.navigateTo(path);
      }

      return;
    }
    try {
      await driveStore.mount(drive);
      _navigateToMounted(drive.id, openInNewTab: inNewTab);
    } catch (e) {
      final error = e.toString().toLowerCase();
      if (!error.contains('not authorized') &&
          !error.contains('polkit') &&
          !error.contains('authenticate')) {
        return;
      }
      if (!mounted) return;
      final pwd = await showPasswordDialog(
        context,
        title: t.sidebar.drives.mountTitle(name: drive.label),
      );
      if (pwd == null) return;
      try {
        await driveStore.mountWithPassword(drive, pwd);
        _navigateToMounted(drive.id, openInNewTab: inNewTab);
      } catch (e, st) {
        log.warn(
          'drives',
          'drive mount with password failed',
          error: e,
          stack: st,
        );
      }
    }
  }

  void _navigateToMounted(String driveId, {bool openInNewTab = false}) {
    Future.microtask(() {
      final mounted = driveStore.drives.value
          .where((d) => d.id == driveId)
          .firstOrNull;
      if (mounted?.isMounted == true) {
        final target = mounted!.mountPoint!;
        if (openInNewTab && widget.onOpenInNewTab != null) {
          widget.onOpenInNewTab!(target);
        } else {
          widget.store.navigateTo(target);
        }
      }
    });
  }

  Future<void> _unmountDrive(Drive drive) async {
    final currentPath = widget.store.currentPath.value;
    final mountPoint = drive.mountPoint;
    try {
      await driveStore.unmount(drive);
      if (mountPoint != null && currentPath.startsWith(mountPoint)) {
        widget.store.navigateTo(PlatformPaths.homePath);
      }
    } catch (e, st) {
      log.warn('drives', 'drive unmount action failed', error: e, stack: st);
    }
  }

  Future<void> _unmountLocation(String path) async {
    final currentPath = widget.store.currentPath.value;
    await LocationResolver.unmount(path);
    if (mounted) setState(() {});
    if (currentPath == path || currentPath.startsWith('$path/')) {
      widget.store.navigateTo(PlatformPaths.homePath);
    }
  }
}
