import 'dart:io';

import 'package:flutter/material.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';
import 'package:waydir/ui/icons/waydir_icons.dart';

import '../../../i18n/strings.g.dart';
import '../../../ui/theme/app_text_styles.dart';
import '../../../ui/theme/app_theme.dart';
import '../../../utils/drag_drop.dart';
import '../../operations/operation_store.dart';
import 'sidebar_models.dart';
import 'sidebar_operations_button.dart';

class SidebarFooter extends StatelessWidget {
  final OperationStore operationStore;
  final bool collapsed;
  final VoidCallback onConnect;

  const SidebarFooter({
    super.key,
    required this.operationStore,
    required this.collapsed,
    required this.onConnect,
  });

  @override
  Widget build(BuildContext context) {
    final border = Border(top: BorderSide(color: AppColors.bgDivider));

    if (collapsed) {
      return DecoratedBox(
        decoration: BoxDecoration(border: border),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ConnectToServerButton(collapsed: true, onTap: onConnect),
              const SizedBox(height: 2),
              SidebarOperationsButton(
                operationStore: operationStore,
                collapsed: true,
              ),
            ],
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(border: border),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          sidebarGutter,
          6,
          sidebarExpandedRightGutter,
          6,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ConnectToServerButton(collapsed: false, onTap: onConnect),
            const SizedBox(height: 2),
            SidebarOperationsButton(operationStore: operationStore),
          ],
        ),
      ),
    );
  }
}

class _ConnectToServerButton extends StatefulWidget {
  final bool collapsed;
  final VoidCallback onTap;

  const _ConnectToServerButton({required this.collapsed, required this.onTap});

  @override
  State<_ConnectToServerButton> createState() => _ConnectToServerButtonState();
}

class _ConnectToServerButtonState extends State<_ConnectToServerButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final color = _hovered ? AppColors.fg : AppColors.fgMuted;

    if (!widget.collapsed) {
      return Tooltip(
        message: t.sidebar.connectToServer,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: sidebarRowPadH),
              decoration: BoxDecoration(
                color: _hovered ? AppColors.bgHover : Colors.transparent,
                borderRadius: BorderRadius.zero,
              ),
              child: Row(
                children: [
                  Icon(
                    WaydirIconsRegular.treeStructure,
                    size: sidebarIconSize,
                    color: color,
                  ),
                  const SizedBox(width: sidebarIconGap),
                  Expanded(
                    child: Text(
                      t.sidebar.connectToServer,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.txt.rowEmphasis.copyWith(color: color),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: t.sidebar.connectToServer,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: _hovered ? AppColors.bgHover : Colors.transparent,
              borderRadius: BorderRadius.zero,
            ),
            alignment: Alignment.center,
            child: Icon(
              WaydirIconsRegular.treeStructure,
              size: 15,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

class SidebarDropTarget extends StatefulWidget {
  final Widget child;
  final Future<void> Function(String path) onDropBookmark;

  const SidebarDropTarget({
    super.key,
    required this.child,
    required this.onDropBookmark,
  });

  @override
  State<SidebarDropTarget> createState() => _SidebarDropTargetState();
}

class _SidebarDropTargetState extends State<SidebarDropTarget> {
  bool _dragOver = false;

  @override
  Widget build(BuildContext context) {
    return DropRegion(
      formats: [Formats.fileUri, formatLocalFile],
      hitTestBehavior: HitTestBehavior.opaque,
      onDropOver: (event) {
        if (!_dragOver) setState(() => _dragOver = true);

        return DropOperation.copy;
      },
      onDropLeave: (_) {
        if (_dragOver) setState(() => _dragOver = false);
      },
      onDropEnded: (_) {
        if (_dragOver) setState(() => _dragOver = false);
      },
      onPerformDrop: (event) async {
        if (isVirtualDrop(event.session)) {
          if (_dragOver) setState(() => _dragOver = false);

          return;
        }
        final paths = await pathsFromSession(event.session);
        for (final path in paths) {
          if (Directory(path).existsSync()) {
            await widget.onDropBookmark(path);
          }
        }
        if (_dragOver) setState(() => _dragOver = false);
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _dragOver
              ? AppColors.accent.withValues(alpha: 0.05)
              : Colors.transparent,
        ),
        child: widget.child,
      ),
    );
  }
}

class SidebarHeader extends StatelessWidget {
  final bool collapsed;
  final bool editing;
  final VoidCallback? onToggle;
  final VoidCallback? onToggleEdit;

  const SidebarHeader({
    super.key,
    required this.collapsed,
    required this.editing,
    required this.onToggle,
    required this.onToggleEdit,
  });

  @override
  Widget build(BuildContext context) {
    final toggle = _HeaderButton(
      icon: collapsed
          ? WaydirIconsRegular.sidebarSimple
          : WaydirIconsRegular.caretLeft,
      tooltip: collapsed ? t.sidebar.expand : t.sidebar.collapse,
      onTap: onToggle,
    );

    return Container(
      height: 32,
      padding: EdgeInsets.only(
        left: collapsed ? 0 : 6,
        right: collapsed ? 0 : 10,
      ),
      child: collapsed
          ? Center(child: toggle)
          : Row(
              children: [
                if (onToggleEdit != null)
                  _HeaderButton(
                    icon: editing
                        ? WaydirIconsRegular.check
                        : WaydirIconsRegular.slidersHorizontal,
                    tooltip: editing
                        ? t.sidebar.editDone
                        : t.sidebar.editLayout,
                    active: editing,
                    onTap: onToggleEdit,
                  ),
                const Spacer(),
                toggle,
              ],
            ),
    );
  }
}

class _HeaderButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback? onTap;

  const _HeaderButton({
    required this.icon,
    required this.tooltip,
    this.active = false,
    required this.onTap,
  });

  @override
  State<_HeaderButton> createState() => _HeaderButtonState();
}

class _HeaderButtonState extends State<_HeaderButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.active
        ? AppColors.fgAccent
        : (_hovered ? AppColors.fg : AppColors.fgMuted);

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: widget.active
                  ? AppColors.bgSelectedMuted
                  : (_hovered ? AppColors.bgHover : Colors.transparent),
              borderRadius: BorderRadius.zero,
            ),
            child: SizedBox(
              width: 26,
              height: 26,
              child: Center(child: Icon(widget.icon, size: 14, color: color)),
            ),
          ),
        ),
      ),
    );
  }
}

class SectionRailDivider extends StatelessWidget {
  const SectionRailDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: Container(height: 1, color: AppColors.bgDivider),
    );
  }
}
