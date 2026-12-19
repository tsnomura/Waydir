part of '../waydir_shell.dart';

mixin _WaydirMenuMixin
    on
        State<WaydirShell>,
        _WaydirStateBase,
        _WaydirActionsMixin,
        _WaydirTerminalMixin,
        _WaydirPluginsMixin {
  Future<void> _handleBackgroundContextMenu(Offset position) async {
    final store = _active;
    final canPaste = !store.isTrashView && await store.hasPasteableFiles();
    if (!mounted) return;
    showContextMenu(
      context: context,
      position: position,
      items: _backgroundMenuItems(store, canPaste: canPaste),
      onSelect: _handleBackgroundMenuAction,
    );
  }

  List<ContextMenuItem> _backgroundMenuItems(
    NavigationStore store, {
    required bool canPaste,
  }) {
    if (store.isTrashView) {
      return [
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowClockwise,
          label: t.toolbar.refresh,
          action: 'refresh',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.selectionAll,
          label: t.menu.selectAll,
          action: 'select_all',
        ),
      ];
    }
    final items = <ContextMenuItem>[
      if (canPaste) ...[
        ContextMenuItem(
          icon: WaydirIconsRegular.clipboard,
          label: t.menu.paste,
          action: 'paste',
        ),
        ContextMenuItem.divider,
      ],
      ContextMenuItem(
        icon: WaydirIconsRegular.terminal,
        label: t.menu.openInTerminal,
        action: 'open_in_terminal',
      ),
      ContextMenuItem(
        icon: WaydirIconsRegular.folderPlus,
        label: t.toolbar.newFolder,
        action: 'new_folder',
      ),
      ContextMenuItem(
        icon: WaydirIconsRegular.arrowClockwise,
        label: t.toolbar.refresh,
        action: 'refresh',
      ),
      ContextMenuItem.divider,
      ContextMenuItem(
        icon: WaydirIconsRegular.selectionAll,
        label: t.menu.selectAll,
        action: 'select_all',
      ),
      ContextMenuItem.divider,
      sortMenuParent(store),
      ContextMenuItem.divider,
      ContextMenuItem(
        icon: WaydirIconsRegular.info,
        label: t.menu.properties,
        action: 'properties',
      ),
    ];

    final pluginItems = _backgroundPluginItems();
    if (pluginItems.isNotEmpty) {
      items.add(ContextMenuItem.divider);
      items.addAll(pluginItems);
    }

    return items;
  }

  void _handleBackgroundMenuAction(String action) {
    final store = _active;
    if (action.startsWith('plugin:')) {
      _runPluginAction(action, background: true);

      return;
    }
    if (handleSortMenuAction(store, action)) return;
    switch (action) {
      case 'paste':
        store.paste();
      case 'new_folder':
        store.startCreate();
      case 'refresh':
        store.reload();
      case 'select_all':
        store.selectAll();
      case 'open_in_terminal':
        _openInTerminal(store.currentPath.value);
      case 'properties':
        _openFolderProperties(store.currentPath.value);
    }
  }

  List<ContextMenuItem> _backgroundPluginItems() {
    final contributions = PluginStore.instance.backgroundContributions();

    return [
      for (final c in contributions)
        ContextMenuItem(
          icon: pluginGlyph(c.icon),
          label: c.title,
          action: c.fullActionId,
          iconPath: _pluginIconPath(c),
        ),
    ];
  }

  Future<void> _handleContextMenu(
    FileSelectionEvent event,
    Offset position,
  ) async {
    final store = _active;
    store.onContextMenu(event);
    store.setTargetOverride(
      store.selectedPaths.value.contains(event.entry.path)
          ? null
          : [event.entry],
    );
    void clearTargets() => store.setTargetOverride(null);

    showContextMenu(
      context: context,
      position: position,
      items: _entryMenuItems(store),
      onSelect: _handleMenuAction,
      onClosed: clearTargets,
    );
  }

  List<ContextMenuItem> _entryMenuItems(NavigationStore store) {
    final entries = store.targetEntries;
    final count = entries.length;
    final isSingleFolder =
        count == 1 && entries.first.type == FileItemType.folder;
    final isSingleFile = count == 1 && entries.first.type == FileItemType.file;
    final hasNetworkPath = entries.any(
      (entry) => PlatformPaths.isNetworkPath(entry.realPath),
    );
    final canVerifyChecksum =
        isSingleFile &&
        !PlatformPaths.isRemoteUri(entries.first.realPath) &&
        !FileSystemService.isInsideArchive(entries.first.realPath);
    final isRecursive = store.searchActive.value && store.searchRecursive.value;
    final canTag = entries.every(
      (e) =>
          !PlatformPaths.isRemoteUri(e.path) &&
          !PlatformPaths.isNetworkPath(e.path) &&
          !FileSystemService.isInsideArchive(e.realPath),
    );

    final openWithItems = isSingleFile
        ? _openWithItemsFor(entries.first)
        : const <ContextMenuItem>[];

    final archiveEntries = entries
        .where(
          (e) =>
              e.type == FileItemType.file &&
              ArchivePath.isArchiveName(e.name) &&
              !FileSystemService.isInsideArchive(e.path),
        )
        .toList();
    final canExtract =
        archiveEntries.isNotEmpty && archiveEntries.length == count;
    final canCompress =
        entries.isNotEmpty &&
        entries.every((e) => !FileSystemService.isInsideArchive(e.path));
    final compressBase = count == 1
        ? (entries.first.type == FileItemType.folder
              ? entries.first.name
              : p.basenameWithoutExtension(entries.first.name))
        : _sanitizeArchiveBase(
            p.basename(store.currentPath.value),
            store.currentPath.value,
          );
    final compressItem = canCompress
        ? ContextMenuItem(
            icon: WaydirIconsRegular.fileZip,
            label: t.menu.compress,
            action: 'compress',
            children: [
              ContextMenuItem(
                icon: WaydirIconsRegular.fileZip,
                label: t.menu.compressTo(name: '$compressBase.zip'),
                action: 'compress_zip',
              ),
              ContextMenuItem(
                icon: WaydirIconsRegular.fileZip,
                label: t.menu.compressTo(name: '$compressBase.tar.gz'),
                action: 'compress_targz',
              ),
              ContextMenuItem.divider,
              ContextMenuItem(
                icon: WaydirIconsRegular.slidersHorizontal,
                label: t.menu.compressOptions,
                action: 'compress_options',
              ),
            ],
          )
        : null;

    final extractItem = canExtract
        ? ContextMenuItem(
            icon: WaydirIconsRegular.archive,
            label: t.menu.extract,
            action: 'extract',
            children: [
              ContextMenuItem(
                icon: WaydirIconsRegular.arrowLineDown,
                label: t.menu.extractHere,
                action: 'extract_here',
              ),
              ContextMenuItem(
                icon: WaydirIconsRegular.folderPlus,
                label: count == 1
                    ? t.menu.extractToFolder(
                        name: FileSystemService.archiveBaseName(
                          archiveEntries.first.name,
                        ),
                      )
                    : t.menu.extractEach,
                action: 'extract_to_folder',
              ),
              if (_shell.isDual.value) ...[
                ContextMenuItem.divider,
                ContextMenuItem(
                  icon: WaydirIconsRegular.arrowLineDown,
                  label: t.menu.extractToOtherPane,
                  action: 'extract_other_pane',
                ),
                ContextMenuItem(
                  icon: WaydirIconsRegular.folderPlus,
                  label: count == 1
                      ? t.menu.extractToFolderInOtherPane(
                          name: FileSystemService.archiveBaseName(
                            archiveEntries.first.name,
                          ),
                        )
                      : t.menu.extractEachInOtherPane,
                  action: 'extract_to_folder_other_pane',
                ),
              ],
            ],
          )
        : null;

    if (store.isTrashView) {
      return <ContextMenuItem>[
        if (store.canRestoreFromTrash)
          ContextMenuItem(
            icon: WaydirIconsRegular.arrowCounterClockwise,
            label: count == 1
                ? t.menu.restore
                : t.menu.restoreItems(count: count),
            action: 'restore',
          ),
        ContextMenuItem(
          icon: WaydirIconsRegular.trash,
          label: count == 1
              ? t.menu.deletePermanently
              : t.menu.deletePermanentlyItems(count: count),
          action: 'delete_permanent_bin',
          danger: true,
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.info,
          label: t.menu.properties,
          action: 'properties',
        ),
      ];
    }

    final launcherItems = _launcherItems(entries);
    final items = <ContextMenuItem>[
      if (count == 1 && !isSingleFile)
        ContextMenuItem(
          icon: WaydirIconsRegular.folderOpen,
          label: t.menu.open,
          action: 'open',
        ),
      if (count > 1 && entries.every((e) => e.type == FileItemType.file))
        ContextMenuItem(
          icon: WaydirIconsRegular.appWindow,
          label: t.menu.openItems(count: count),
          action: 'open_all',
        ),
      ...launcherItems,
      ...openWithItems,
      ?extractItem,
      ?compressItem,
      if ((isRecursive || store.isTagView) && count == 1)
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openLocation,
          action: 'open_location',
        ),
      if (isSingleFolder) ...[
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowSquareOut,
          label: t.menu.openInNewTab,
          action: 'open_in_new_tab',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.terminal,
          label: t.menu.openInTerminal,
          action: 'open_in_terminal',
        ),
      ],
      ContextMenuItem.divider,
      ContextMenuItem(
        icon: WaydirIconsRegular.copy,
        label: t.menu.copy,
        action: 'copy',
      ),
      ContextMenuItem(
        icon: WaydirIconsRegular.scissors,
        label: t.menu.cut,
        action: 'cut',
      ),
      ContextMenuItem(
        icon: WaydirIconsRegular.clipboard,
        label: t.menu.paste,
        action: 'paste',
      ),
      ContextMenuItem(
        icon: WaydirIconsRegular.copy,
        label: t.menu.duplicate,
        action: 'duplicate',
        shortcut: AppShortcuts.getById('duplicate').displayKeys,
      ),
      if (count == 1) ContextMenuItem.divider,
      if (count == 1)
        ContextMenuItem(
          icon: WaydirIconsRegular.copy,
          label: t.menu.copyPath,
          action: 'copy_path',
        ),
      if (canVerifyChecksum)
        ContextMenuItem(
          icon: WaydirIconsRegular.checkSquare,
          label: t.menu.verifyChecksum,
          action: 'verify_checksum',
        ),
      if (count >= 1 && canTag) _tagsSubmenu(entries),
      ContextMenuItem.divider,
      if (count == 1)
        ContextMenuItem(
          icon: WaydirIconsRegular.pencilSimple,
          label: t.menu.rename,
          action: 'rename',
          shortcut: AppShortcuts.getById('rename').displayKeys,
        ),
      if (count >= 2)
        ContextMenuItem(
          icon: WaydirIconsRegular.pencilSimple,
          label: t.menu.multiRename,
          action: 'multi_rename',
        ),
      if (!hasNetworkPath)
        ContextMenuItem(
          icon: WaydirIconsRegular.trashSimple,
          label: count == 1
              ? t.menu.moveToTrash
              : t.menu.moveToTrashItems(count: count),
          action: 'trash',
        ),
      ContextMenuItem(
        icon: WaydirIconsRegular.trash,
        label: count == 1
            ? t.menu.deletePermanently
            : t.menu.deletePermanentlyItems(count: count),
        action: 'delete_permanent',
        danger: true,
      ),
      ContextMenuItem.divider,
      ContextMenuItem(
        icon: WaydirIconsRegular.info,
        label: t.menu.properties,
        action: 'properties',
      ),
    ];

    final pluginItems = _pluginContextItems(entries);
    if (pluginItems.isNotEmpty) {
      items.add(ContextMenuItem.divider);
      items.addAll(pluginItems);
    }

    return items;
  }

  ContextMenuItem _tagsSubmenu(List<FileEntry> entries) {
    final paths = [for (final e in entries) e.path];

    return ContextMenuItem(
      icon: WaydirIconsRegular.bookmarkSimple,
      label: t.tags.menuLabel,
      action: 'tags',
      children: [
        for (final tag in TagStore.instance.tags.value)
          ContextMenuItem(
            icon: WaydirIconsRegular.bookmarkSimple,
            leading: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: tag.color,
                shape: BoxShape.circle,
              ),
            ),
            label: tag.name,
            action: 'tag_toggle:${tag.id}',
            isToggle: true,
            toggleSignal: computed(() {
              final assigned = _active.fileTags.value;

              return paths.isNotEmpty &&
                  paths.every((p) => assigned[p]?.contains(tag.id) ?? false);
            }),
          ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.plus,
          label: t.tags.newTagDots,
          action: 'tag_new',
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.x,
          label: t.tags.clear,
          action: 'tag_clear',
        ),
      ],
    );
  }

  List<ContextMenuItem> _pluginContextItems(List<FileEntry> entries) {
    final contributions = PluginStore.instance.contextContributionsFor(entries);
    ContextMenuItem leaf(PluginContribution c) => ContextMenuItem(
      icon: pluginGlyph(c.icon),
      label: c.title,
      action: c.fullActionId,
      iconPath: _pluginIconPath(c),
    );

    final items = <ContextMenuItem>[];
    final groupIndex = <String, int>{};
    for (final c in contributions) {
      final group = c.group;
      if (group == null) {
        items.add(leaf(c));
        continue;
      }
      final at = groupIndex[group];
      if (at == null) {
        groupIndex[group] = items.length;
        items.add(
          ContextMenuItem(
            icon: pluginGlyph(c.icon),
            label: group,
            action: 'plugin-group:$group',
            iconPath: _pluginIconPath(c),
            children: [leaf(c)],
          ),
        );
      } else {
        final parent = items[at];
        items[at] = ContextMenuItem(
          icon: parent.icon,
          label: parent.label,
          action: parent.action,
          iconPath: parent.iconPath,
          children: [...parent.children!, leaf(c)],
        );
      }
    }

    return items;
  }

  String? _pluginIconPath(PluginContribution c) => c.iconPath;

  ContextMenuItem get _openItem => ContextMenuItem(
    icon: WaydirIconsRegular.folderOpen,
    label: t.menu.open,
    action: 'open',
  );

  ContextMenuItem get _chooserItem => ContextMenuItem(
    icon: WaydirIconsRegular.dotsThreeOutline,
    label: t.menu.openWithChoose,
    action: 'open_with_choose',
  );

  /// Returns the "Open / Open with" items synchronously so the context menu
  /// can be shown immediately. On Linux the preferred-app lookup spawns
  /// `xdg-mime` subprocesses, so it is resolved off the menu path and cached
  /// per extension; the first menu for a given type shows the generic items,
  /// subsequent ones show the resolved default app.
  List<ContextMenuItem> _openWithItemsFor(FileEntry entry) {
    _openWithEntry = entry;

    if (PlatformPaths.isWindows || PlatformPaths.isMacOS) {
      return [_openItem, _chooserItem];
    }

    final key = entry.extension.toLowerCase();
    final cached = _openWithCache[key];
    if (cached != null) return cached;
    _warmOpenWith(entry.realPath, key);

    return [_openItem, _chooserItem];
  }

  Future<void> _warmOpenWith(String path, String key) async {
    if (!_openWithWarming.add(key)) return;
    try {
      final options = await OpenService.optionsFor(path);
      final preferred = options.defaultApp;
      _openWithCache[key] = preferred == null
          ? [_openItem, _chooserItem]
          : [
              ContextMenuItem(
                icon: WaydirIconsRegular.appWindow,
                label: t.menu.openWithApp(app: preferred.name),
                action: 'open',
                iconPath: preferred.iconPath,
              ),
              _chooserItem,
            ];
    } catch (e, st) {
      log.warn(
        'open-with',
        'failed to warm open-with menu',
        error: e,
        stack: st,
      );
    } finally {
      _openWithWarming.remove(key);
    }
  }

  @override
  void _showOpenMenuFor(FileEntry entry, Offset position, VoidCallback done) {
    final items = [
      ..._launcherItems([entry]),
      ..._openWithItemsFor(entry),
    ];
    if (items.isEmpty) return;
    showContextMenu(
      context: context,
      position: position,
      items: items,
      keyboard: true,
      onSelect: (action) {
        done();
        if (action == 'open') {
          _active.onOpen(entry);
        } else {
          _handleMenuAction(action);
        }
      },
    );
  }

  void _handleMenuAction(String action) {
    final store = _active;
    if (action.startsWith('launcher:')) {
      _handleLauncherAction(action.substring('launcher:'.length));

      return;
    }
    if (action.startsWith('tag_toggle:')) {
      final id = int.tryParse(action.substring('tag_toggle:'.length));
      if (id != null) {
        final paths = [for (final e in store.targetEntries) e.path];
        store.toggleTag(paths, id);
      }

      return;
    }
    if (action == 'tag_clear') {
      final paths = [for (final e in store.targetEntries) e.path];
      store.clearTags(paths);

      return;
    }
    if (action == 'tag_new') {
      final paths = [for (final e in store.targetEntries) e.path];
      showTagEditDialog(context).then((created) {
        if (!mounted) return;
        _restoreFocus();
        if (created && paths.isNotEmpty) {
          final newest = TagStore.instance.tags.value.lastOrNull;
          if (newest != null) store.toggleTag(paths, newest.id);
        }
      });

      return;
    }
    switch (action) {
      case 'open':
        store.openSelected();
      case 'open_all':
        _openAll(store.targetEntries);
      case 'open_with_choose':
        final entry = _openWithEntry;
        if (entry != null) {
          showOpenWithDialog(
            context: context,
            entry: entry,
          ).then((_) => _restoreFocus());
        }
      case 'open_with_system':
        final entry = _openWithEntry;
        if (entry != null) {
          OpenService.systemOpenWithDialog(entry.realPath);
        }
      case 'copy':
        store.copySelected();
        final count = store.targetEntries.length;
        if (count > 0) {
          showToast(
            context: context,
            message: t.toast.copiedItems(count: count),
          );
        }
      case 'cut':
        store.cutSelected();
        final count = store.targetEntries.length;
        if (count > 0) {
          showToast(
            context: context,
            message: t.toast.cutItems(count: count),
          );
        }
      case 'compress_zip':
        _quickCompress(ArchiveFormat.zip);
      case 'compress_targz':
        _quickCompress(ArchiveFormat.tarGz);
      case 'compress_options':
        _compressWithOptions();
      case 'extract_here':
        _extractSelected(toOwnFolder: false);
      case 'extract_to_folder':
        _extractSelected(toOwnFolder: true);
      case 'extract_other_pane':
        _extractSelected(toOwnFolder: false, toOtherPane: true);
      case 'extract_to_folder_other_pane':
        _extractSelected(toOwnFolder: true, toOtherPane: true);
      case 'paste':
        store.paste();
      case 'duplicate':
        unawaited(_duplicateSelected(store));
      case 'copy_path':
        store.copySelectedPaths();
      case 'verify_checksum':
        final entries = store.targetEntries;
        if (entries.length == 1 && entries.first.type == FileItemType.file) {
          showChecksumDialog(
            context: context,
            entry: entries.first,
          ).then((_) => _restoreFocus());
        }
      case 'rename':
        store.startRename();
      case 'multi_rename':
        _multiRename(store);
      case 'trash':
        _confirmAndDelete(forceTrash: true);
      case 'delete_permanent':
        _confirmAndDelete(forcePermanent: true);
      case 'restore':
        store.restoreSelectedFromTrash();
      case 'delete_permanent_bin':
        store.deletePermanentlySelectedFromTrash();
      case 'open_in_terminal':
        final entries = store.targetEntries;
        if (entries.length == 1 && entries.first.type == FileItemType.folder) {
          _openInTerminal(entries.first.path);
        }
      case 'open_location':
        final entries = store.targetEntries;
        if (entries.length == 1) {
          store.revealInFolder(entries.first.path);
        }
      case 'open_in_new_tab':
        final entries = store.targetEntries;
        if (entries.length == 1 && entries.first.type == FileItemType.folder) {
          _shell.activePane.value!.tabs.addTab(entries.first.path);
        }
      case 'properties':
        _openPropertiesFromMenu(store);
      default:
        if (action.startsWith('plugin:')) _runPluginAction(action);
    }
  }

  /// Items and select-handler for the "View" menu category. Reads signals'
  /// `.value` directly without subscribing, so it can be called either from
  /// inside a reactive builder (the mouse-driven button) or as a one-off
  /// snapshot (the F10 popup).
  (List<ContextMenuItem>, void Function(String action)) _viewMenuContent() {
    final store = _active;
    final onSftp = PlatformPaths.isSftpUri(store.currentPath.value);
    final treeMode = SettingsStore.instance.fileViewMode.value == 'tree';

    return (
      [
        ContextMenuItem(
          icon: WaydirIconsRegular.columns,
          label: t.menu.dualPaneMode,
          action: 'toggle_dual',
          isToggle: true,
          toggleSignal: _shell.isDual,
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.list,
          label: t.toolbar.listView,
          action: 'view_list',
          toggleSignal: computed(
            () => SettingsStore.instance.fileViewMode.value == 'list',
          ),
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.treeStructure,
          label: t.toolbar.treeView,
          action: 'view_tree',
          toggleSignal: computed(
            () => SettingsStore.instance.fileViewMode.value == 'tree',
          ),
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.squaresFour,
          label: t.toolbar.gridView,
          action: 'view_grid',
          toggleSignal: computed(
            () => SettingsStore.instance.fileViewMode.value == 'grid',
          ),
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.folderOpen,
          label: t.menu.treeExpandLevel,
          action: 'tree_expand_level',
          shortcut: AppShortcuts.getById('tree_expand_level').displayKeys,
          enabled: treeMode,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.folder,
          label: t.menu.treeCollapseAll,
          action: 'tree_collapse_all',
          shortcut: AppShortcuts.getById('tree_collapse_all').displayKeys,
          enabled: treeMode,
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.eye,
          label: t.menu.showHidden,
          action: 'toggle_hidden',
          isToggle: true,
          toggleSignal: SettingsStore.instance.showHiddenDefault,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.image,
          label: t.menu.remoteThumbnails,
          action: 'toggle_remote_thumbnails',
          isToggle: true,
          enabled: onSftp,
          toggleSignal: store.remoteThumbnails,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.eye,
          label: t.menu.quickLookPane,
          action: 'quick_look_bottom',
          shortcut: AppShortcuts.getById('quick_look_bottom').displayKeys,
          isToggle: true,
          toggleSignal: computed(() {
            if (!_shell.ready.value) return false;
            final slot = _quickLookSlot();

            return _shell.quickLookActive.value[slot] &&
                _shell.terminalVisible.value[slot];
          }),
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.sidebarSimple,
          label: t.menu.sidePanel,
          action: 'toggle_side_panel',
          shortcut: AppShortcuts.getById('toggle_side_panel').displayKeys,
          isToggle: true,
          toggleSignal: computed(() => _shell.ready.value && _sidePanelVisible),
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.speakerSlash,
          label: t.menu.muteAudio,
          action: 'toggle_mute',
          shortcut: AppShortcuts.getById('toggle_mute').displayKeys,
          isToggle: true,
          toggleSignal: SettingsStore.instance.quickLookMuteAudio,
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowUp,
          label: t.menu.sendDirectoryToLinked,
          action: 'send_directory_to_linked',
          enabled: onSftp,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.downloadSimple,
          label: t.menu.openLinkedDirectory,
          action: 'open_linked_directory',
          enabled: onSftp || SftpSessionManager.activeRoots().isNotEmpty,
        ),
      ],
      (action) {
        switch (action) {
          case 'toggle_dual':
            _shell.toggleDual();
          case 'view_list':
            SettingsStore.instance.fileViewMode.value = 'list';
          case 'view_tree':
            SettingsStore.instance.fileViewMode.value = 'tree';
          case 'view_grid':
            SettingsStore.instance.fileViewMode.value = 'grid';
          case 'tree_expand_level':
            _active.expandTreeLevel();
          case 'tree_collapse_all':
            _active.collapseTree();
          case 'toggle_hidden':
            _toggleShowHiddenGlobal();
          case 'toggle_remote_thumbnails':
            _active.toggleRemoteThumbnails();
          case 'quick_look_bottom':
            unawaited(_toggleQuickLookPane(_quickLookSlot()));
          case 'toggle_side_panel':
            _toggleSidePanel();
          case 'toggle_mute':
            _toggleMute();
          case 'send_directory_to_linked':
            _sendDirectoryToLinked();
          case 'open_linked_directory':
            _openLinkedDirectory();
        }
      },
    );
  }

  /// Items and select-handler for the "Selection" menu category. See
  /// [_viewMenuContent] for why this reads signals outside a reactive
  /// context.
  (List<ContextMenuItem>, void Function(String action))
  _selectionMenuContent() {
    final store = _active;
    final selectedCount = store.selectedCount.value;
    final hasVisibleFiles = store.visibleFiles.value.isNotEmpty;

    return (
      [
        ContextMenuItem(
          icon: WaydirIconsRegular.selectionAll,
          label: t.menu.selectAll,
          action: 'select_all',
          shortcut: AppShortcuts.getById('select_all').displayKeys,
          enabled: hasVisibleFiles,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.selectionAll,
          label: t.menu.selectByPattern,
          action: 'select_pattern',
          shortcut: AppShortcuts.getById('select_pattern').displayKeys,
          enabled: hasVisibleFiles,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.selectionAll,
          label: t.menu.deselectAll,
          action: 'deselect_all',
          shortcut: AppShortcuts.getById('deselect_all').displayKeys,
          enabled: selectedCount > 0,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.arrowsLeftRight,
          label: t.menu.invertSelection,
          action: 'invert_selection',
          shortcut: AppShortcuts.getById('invert_selection').displayKeys,
          enabled: hasVisibleFiles,
        ),
        ContextMenuItem.divider,
        ContextMenuItem(
          icon: WaydirIconsRegular.floppyDisk,
          label: t.menu.saveSelection,
          action: 'save_selection',
          shortcut: AppShortcuts.getById('save_selection').displayKeys,
          enabled: selectedCount > 0,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.fileTxt,
          label: t.menu.loadSelection,
          action: 'load_selection',
          shortcut: AppShortcuts.getById('load_selection').displayKeys,
          enabled: hasVisibleFiles,
        ),
      ],
      _handleSelectionMenuAction,
    );
  }

  /// Items and select-handler for the "Terminal" menu category. See
  /// [_viewMenuContent] for why this reads signals outside a reactive
  /// context.
  (List<ContextMenuItem>, void Function(String action)) _terminalMenuContent() {
    return (
      [
        ContextMenuItem(
          icon: WaydirIconsRegular.terminal,
          label: t.menu.toggleTerminal,
          action: 'terminal_toggle',
          shortcut: AppShortcuts.getById('toggle_terminal').displayKeys,
          isToggle: true,
          toggleSignal: computed(
            () =>
                _shell.ready.value &&
                _shell.terminalVisible.value[_terminalSlotForActivePane()],
          ),
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.plus,
          label: t.menu.newTerminalTab,
          action: 'terminal_new_tab',
          shortcut: AppShortcuts.getById('new_terminal_tab').displayKeys,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.x,
          label: t.menu.closeTerminalTab,
          action: 'terminal_close_tab',
          shortcut: AppShortcuts.getById('close_terminal_tab').displayKeys,
        ),
      ],
      (action) {
        if (!_shell.ready.value) return;
        final slot = _terminalSlotForActivePane();
        switch (action) {
          case 'terminal_toggle':
            _toggleTerminalSlot(slot);
          case 'terminal_new_tab':
            _newTerminalTab(slot);
          case 'terminal_close_tab':
            final tab = _shell.activeTerminalForSlot(slot);
            if (tab != null) _closeTerminalTab(tab.id);
        }
      },
    );
  }

  Widget _buildViewMenu() {
    return SignalBuilder(
      builder: (_) {
        if (!_shell.ready.value) return const SizedBox.shrink();
        final (viewItems, viewOnSelect) = _viewMenuContent();
        final (selectionItems, selectionOnSelect) = _selectionMenuContent();
        final (terminalItems, terminalOnSelect) = _terminalMenuContent();

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TitleMenuButton(
              label: t.menu.view,
              items: viewItems,
              onSelect: viewOnSelect,
            ),
            TitleMenuButton(
              label: t.keybindings.categories.selection,
              items: selectionItems,
              onSelect: selectionOnSelect,
            ),
            TitleMenuButton(
              label: t.keybindings.categories.terminal,
              items: terminalItems,
              onSelect: terminalOnSelect,
            ),
          ],
        );
      },
    );
  }

  /// Opens the F10 menu-bar popup at the current mouse cursor position, with
  /// one top-level item per menu-bar category (each carrying that
  /// category's real items as [ContextMenuItem.children]). Reuses the
  /// already-correct cascading-submenu mechanism in [showContextMenu] rather
  /// than driving keyboard focus across the mouse-only title-bar buttons.
  void _showMenuBarPopup() {
    if (!_shell.ready.value) return;

    final (appItems, appOnSelect) = buildAppMenuItems();
    final (viewItems, viewOnSelect) = _viewMenuContent();
    final (selectionItems, selectionOnSelect) = _selectionMenuContent();
    final (terminalItems, terminalOnSelect) = _terminalMenuContent();
    final (pluginItems, pluginsOnSelect) = buildPluginsMenuItems(
      PluginStore.instance.menubarContributions(),
      _runPluginAction,
    );
    final (helpItems, helpOnSelect) = buildHelpMenuItems();

    showContextMenu(
      context: context,
      position: CursorPosition.lastKnownPosition ?? Offset.zero,
      items: [
        ContextMenuItem(
          icon: WaydirIconsRegular.appWindow,
          label: t.app.title,
          action: 'menu_category_waydir',
          children: appItems,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.eye,
          label: t.menu.view,
          action: 'menu_category_view',
          children: viewItems,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.selectionAll,
          label: t.keybindings.categories.selection,
          action: 'menu_category_selection',
          children: selectionItems,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.terminal,
          label: t.keybindings.categories.terminal,
          action: 'menu_category_terminal',
          children: terminalItems,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.gearSix,
          label: t.preferences.plugins.title,
          action: 'menu_category_plugins',
          children: pluginItems,
        ),
        ContextMenuItem(
          icon: WaydirIconsRegular.info,
          label: t.appMenu.help,
          action: 'menu_category_help',
          children: helpItems,
        ),
      ],
      onSelect: (action) {
        // Top-level category items all have children, so showContextMenu
        // never fires onSelect for them — only for a leaf picked from
        // inside one of the per-category children lists below.
        appOnSelect(action);
        viewOnSelect(action);
        selectionOnSelect(action);
        terminalOnSelect(action);
        pluginsOnSelect(action);
        helpOnSelect(action);
      },
      keyboard: true,
    );
  }

  void _handleSelectionMenuAction(String action) {
    final store = _active;
    switch (action) {
      case 'select_all':
        store.selectAll();
      case 'select_pattern':
        _openSelectPattern();
      case 'deselect_all':
        store.deselectAll();
      case 'invert_selection':
        store.invertSelection();
      case 'save_selection':
        _saveSelectionToFile();
      case 'load_selection':
        _loadSelectionFromFile();
    }
  }

  List<PlatformMenu> _platformViewMenus() {
    final store = _shell.ready.value ? _active : null;
    final selectedCount = store?.selectedCount.value ?? 0;
    final hasVisibleFiles = store?.visibleFiles.value.isNotEmpty ?? false;
    final treeMode = SettingsStore.instance.fileViewMode.value == 'tree';

    return [
      PlatformMenu(
        label: t.menu.view,
        menus: [
          PlatformMenuItem(
            label: t.menu.dualPaneMode,
            onSelected: () {
              if (_shell.ready.value) _shell.toggleDual();
            },
          ),
          PlatformMenuItem(
            label: t.toolbar.listView,
            onSelected: () {
              SettingsStore.instance.fileViewMode.value = 'list';
            },
          ),
          PlatformMenuItem(
            label: t.toolbar.treeView,
            onSelected: () {
              SettingsStore.instance.fileViewMode.value = 'tree';
            },
          ),
          PlatformMenuItem(
            label: t.toolbar.gridView,
            onSelected: () {
              SettingsStore.instance.fileViewMode.value = 'grid';
            },
          ),
          PlatformMenuItem(
            label: t.menu.treeExpandLevel,
            onSelected: treeMode ? store?.expandTreeLevel : null,
          ),
          PlatformMenuItem(
            label: t.menu.treeCollapseAll,
            onSelected: treeMode ? store?.collapseTree : null,
          ),
          PlatformMenuItem(
            label: t.menu.showHidden,
            onSelected: _toggleShowHiddenGlobal,
          ),
          PlatformMenuItem(
            label: t.menu.remoteThumbnails,
            onSelected:
                store != null &&
                    PlatformPaths.isSftpUri(store.currentPath.value)
                ? store.toggleRemoteThumbnails
                : null,
          ),
          PlatformMenuItem(
            label: t.menu.quickLookPane,
            onSelected: () {
              if (_shell.ready.value) {
                unawaited(_toggleQuickLookPane(_quickLookSlot()));
              }
            },
          ),
          PlatformMenuItem(
            label: t.menu.sidePanel,
            onSelected: () {
              if (_shell.ready.value) _toggleSidePanel();
            },
          ),
          PlatformMenuItem(label: t.menu.muteAudio, onSelected: _toggleMute),
        ],
      ),
      PlatformMenu(
        label: t.keybindings.categories.selection,
        menus: [
          PlatformMenuItem(
            label: t.menu.selectAll,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyA,
              meta: true,
            ),
            onSelected: hasVisibleFiles ? () => _active.selectAll() : null,
          ),
          PlatformMenuItem(
            label: t.menu.selectByPattern,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyS,
              meta: true,
            ),
            onSelected: hasVisibleFiles ? _openSelectPattern : null,
          ),
          PlatformMenuItem(
            label: t.menu.deselectAll,
            shortcut: const SingleActivator(LogicalKeyboardKey.escape),
            onSelected: selectedCount > 0 ? () => _active.deselectAll() : null,
          ),
          PlatformMenuItem(
            label: t.menu.invertSelection,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyI,
              meta: true,
            ),
            onSelected: hasVisibleFiles
                ? () => _active.invertSelection()
                : null,
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: t.menu.saveSelection,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyS,
                  meta: true,
                  shift: true,
                ),
                onSelected: selectedCount > 0 ? _saveSelectionToFile : null,
              ),
              PlatformMenuItem(
                label: t.menu.loadSelection,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyL,
                  meta: true,
                  shift: true,
                ),
                onSelected: hasVisibleFiles ? _loadSelectionFromFile : null,
              ),
            ],
          ),
        ],
      ),
      ?_platformTerminalMenu(),
    ];
  }

  PlatformMenu? _platformTerminalMenu() {
    return PlatformMenu(
      label: t.keybindings.categories.terminal,
      menus: [
        PlatformMenuItem(
          label: t.menu.toggleTerminal,
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyJ,
            meta: true,
            shift: true,
          ),
          onSelected: () {
            if (_shell.ready.value) {
              _toggleTerminalSlot(_terminalSlotForActivePane());
            }
          },
        ),
        PlatformMenuItem(
          label: t.menu.newTerminalTab,
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyT,
            meta: true,
            shift: true,
          ),
          onSelected: () {
            if (_shell.ready.value) {
              _newTerminalTab(_terminalSlotForActivePane());
            }
          },
        ),
        PlatformMenuItem(
          label: t.menu.closeTerminalTab,
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyW,
            meta: true,
            shift: true,
          ),
          onSelected: () {
            if (!_shell.ready.value) return;
            final tab = _shell.activeTerminalForSlot(
              _terminalSlotForActivePane(),
            );
            if (tab != null) _closeTerminalTab(tab.id);
          },
        ),
      ],
    );
  }
}
