import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/ui/icons/waydir_icons.dart';
import 'package:signals/signals_flutter.dart';
import '../../core/archive/archive_path.dart';
import '../../core/platform/platform_paths.dart';
import '../../i18n/strings.g.dart';
import '../../ui/overlays/context_menu.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/theme/app_text_styles.dart';
import '../drives/drive_store.dart';
import 'tab_state.dart';
import 'tabs_store.dart';

enum TabLocationKind { local, removable, network, sftp, archive }

TabLocationKind classifyTabLocation(String path) {
  if (PlatformPaths.isSftpUri(path)) return TabLocationKind.sftp;
  if (PlatformPaths.isRemoteUri(path)) return TabLocationKind.network;
  if (ArchivePath.resolve(path) != null) return TabLocationKind.archive;
  if (PlatformPaths.isNetworkPath(path)) return TabLocationKind.network;
  for (final drive in driveStore.drives.value) {
    final mountPoint = drive.mountPoint;
    if (mountPoint == null) continue;
    final prefix = mountPoint.endsWith(PlatformPaths.separator)
        ? mountPoint
        : '$mountPoint${PlatformPaths.separator}';
    if (path != mountPoint && !path.startsWith(prefix)) continue;
    if (drive.isNetwork) return TabLocationKind.network;
    if (drive.isRemovable) return TabLocationKind.removable;

    return TabLocationKind.local;
  }

  return TabLocationKind.local;
}

IconData _iconForTabLocation(TabLocationKind kind) => switch (kind) {
  TabLocationKind.local => WaydirIconsRegular.folder,
  TabLocationKind.removable => WaydirIconsRegular.usb,
  TabLocationKind.network => WaydirIconsRegular.treeStructure,
  TabLocationKind.sftp => WaydirIconsRegular.desktopTower,
  TabLocationKind.archive => WaydirIconsRegular.fileArchive,
};

final _driveLetterPattern = RegExp(r'^([A-Za-z]):[\\/]');

String? tabDriveLetter(String path) {
  if (!PlatformPaths.isWindows) return null;

  return _driveLetterPattern.firstMatch(path)?.group(1)?.toUpperCase();
}

/// Carried by a tab chip's [Draggable] for the whole time it's being
/// dragged, whether it lands back in its own pane's strip (reordered) or
/// the other pane's (moved there). [moveToOtherPane] is the dragged chip's
/// own pane's already-bound move callback — null when there's no second
/// pane to move to — so whichever [TabStrip] accepts the drop doesn't need
/// to know anything about where the tab came from — calling it resolves
/// "the other pane" relative to the source on its own.
class DraggedTabPayload {
  final String tabId;
  final void Function(String tabId, {int? index})? moveToOtherPane;

  const DraggedTabPayload({required this.tabId, required this.moveToOtherPane});
}

class TabChip extends StatefulWidget {
  final TabState tab;
  final int index;
  final TabsStore tabsStore;
  final void Function(String tabId, {int? index})? onMoveToOtherPane;

  const TabChip({
    super.key,
    required this.tab,
    required this.index,
    required this.tabsStore,
    this.onMoveToOtherPane,
  });

  @override
  State<TabChip> createState() => _TabChipState();
}

const selectTabActionPrefix = 'select_tab:';

List<ContextMenuItem> buildTabListMenuItems(TabsStore tabsStore) {
  final tabs = tabsStore.tabs.value;
  final activeIdx = tabsStore.activeIndex.value;
  final canClose = tabs.length > 1;
  final titleCounts = <String, int>{};
  for (final tab in tabs) {
    final title = tab.title.value;
    titleCounts[title] = (titleCounts[title] ?? 0) + 1;
  }

  return [
    for (final (index, tab) in tabs.indexed)
      () {
        final title = tab.title.value;
        final path = tab.store.currentPath.value;
        final parent = (titleCounts[title] ?? 0) > 1
            ? p.basename(PlatformPaths.parentOf(path))
            : '';
        final hint = parent.isNotEmpty ? parent : null;
        final isActive = index == activeIdx;
        final icon = isActive
            ? WaydirIconsRegular.check
            : _iconForTabLocation(classifyTabLocation(path));

        return ContextMenuItem(
          icon: icon,
          label: title,
          action: '$selectTabActionPrefix${tab.id}',
          shortcut: hint,
          trailingIcon: canClose ? WaydirIconsRegular.x : null,
          trailingTooltip: canClose ? t.keybindings.closeTab : null,
          onTrailingTap: canClose ? () => tabsStore.closeTab(tab.id) : null,
        );
      }(),
  ];
}

bool handleSelectTabAction(TabsStore tabsStore, String action) {
  if (!action.startsWith(selectTabActionPrefix)) return false;
  final id = action.substring(selectTabActionPrefix.length);
  final idx = tabsStore.tabs.value.indexWhere((t) => t.id == id);
  if (idx >= 0) tabsStore.selectTab(idx);

  return true;
}

class _TabChipState extends State<TabChip> {
  bool _hovered = false;

  void _showContextMenu(Offset position) {
    showContextMenu(
      context: context,
      position: position,
      itemsBuilder: () {
        final tabs = widget.tabsStore.tabs.value;
        final tabExists = tabs.any((t) => t.id == widget.tab.id);
        if (!tabExists) return buildTabListMenuItems(widget.tabsStore);
        final canMove = tabs.length > 1;
        final store = widget.tab.store;
        final onSftp = PlatformPaths.isSftpUri(store.currentPath.value);

        return [
          ContextMenuItem(
            icon: WaydirIconsRegular.arrowsLeftRight,
            label: t.menu.moveTabToOtherPane,
            action: 'move_to_other_pane',
            enabled: canMove && widget.onMoveToOtherPane != null,
          ),
          if (onSftp)
            ContextMenuItem(
              icon: WaydirIconsRegular.image,
              label: t.menu.remoteThumbnails,
              action: 'toggle_remote_thumbnails',
              isToggle: true,
              toggleSignal: store.remoteThumbnails,
            ),
          ContextMenuItem.divider,
          ...buildTabListMenuItems(widget.tabsStore),
        ];
      },
      onSelect: (action) {
        if (handleSelectTabAction(widget.tabsStore, action)) return;
        final tabExists = widget.tabsStore.tabs.value.any(
          (t) => t.id == widget.tab.id,
        );
        if (!tabExists) return;
        switch (action) {
          case 'move_to_other_pane':
            widget.onMoveToOtherPane?.call(widget.tab.id);
          case 'toggle_remote_thumbnails':
            widget.tab.store.toggleRemoteThumbnails();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final isActive = widget.tabsStore.activeIndex.value == widget.index;
        final title = widget.tab.title.value;
        final fullPath = widget.tab.store.currentPath.value;
        final canClose = widget.tabsStore.tabs.value.length > 1;
        final locationKind = classifyTabLocation(fullPath);
        final driveLetter = tabDriveLetter(fullPath);

        Color bg;
        Color fg;
        if (isActive) {
          bg = AppColors.bgHover;
          fg = AppColors.fg;
        } else if (_hovered) {
          bg = AppColors.bg;
          fg = AppColors.fg;
        } else {
          bg = Colors.transparent;
          fg = AppColors.fgMuted;
        }

        final border = Border(
          right: BorderSide(
            color: (_hovered && !isActive)
                ? Colors.transparent
                : AppColors.bgDivider,
            width: 1,
          ),
        );

        final chip = MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: () => widget.tabsStore.selectTab(widget.index),
            onTertiaryTapDown: canClose
                ? (_) => widget.tabsStore.closeTab(widget.tab.id)
                : null,
            onSecondaryTapUp: (details) =>
                _showContextMenu(details.globalPosition),
            child: Tooltip(
              message: fullPath,
              child: Container(
                height: 30,
                constraints: const BoxConstraints(minWidth: 72, maxWidth: 220),
                decoration: BoxDecoration(color: bg, border: border),
                padding: const EdgeInsets.only(left: 10, right: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _iconForTabLocation(locationKind),
                      size: 14,
                      color: isActive ? AppColors.accent : fg,
                    ),
                    if (driveLetter != null) ...[
                      const SizedBox(width: 4),
                      Text(
                        driveLetter,
                        style: context.txt.keyCap.copyWith(
                          fontSize: 9,
                          color: AppColors.fgSubtle,
                        ),
                      ),
                    ],
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        softWrap: false,
                        style: context.txt.row.copyWith(
                          color: fg,
                          fontWeight: isActive
                              ? FontWeight.w500
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: (canClose && (_hovered || isActive))
                          ? _CloseButton(
                              onTap: () =>
                                  widget.tabsStore.closeTab(widget.tab.id),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        return Draggable<DraggedTabPayload>(
          data: DraggedTabPayload(
            tabId: widget.tab.id,
            moveToOtherPane: widget.onMoveToOtherPane,
          ),
          // Mirrors the reorderable list's own feel: a tab only ever moves
          // left/right, never off into the file list below or out of the
          // window, so there's nothing to confuse it with dropping onto
          // something else or detaching the tab entirely.
          axis: Axis.horizontal,
          // The default (childDragAnchorStrategy) keeps whatever point you
          // grabbed under the cursor — pointerDragAnchorStrategy instead
          // snaps the feedback's top-left to the cursor, which visibly
          // dropped the chip down to wherever you clicked inside it.
          feedback: Material(
            color: Colors.transparent,
            child: Opacity(opacity: 0.85, child: chip),
          ),
          childWhenDragging: Opacity(opacity: 0.4, child: chip),
          child: chip,
        );
      },
    );
  }
}

class _CloseButton extends StatefulWidget {
  final VoidCallback onTap;

  const _CloseButton({required this.onTap});

  @override
  State<_CloseButton> createState() => _CloseButtonState();
}

class _CloseButtonState extends State<_CloseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 18,
          height: 18,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered ? AppColors.bgDivider : Colors.transparent,
            borderRadius: BorderRadius.zero,
          ),
          child: Icon(
            WaydirIconsRegular.x,
            size: 11,
            color: _hovered ? AppColors.fg : AppColors.fgMuted,
          ),
        ),
      ),
    );
  }
}
