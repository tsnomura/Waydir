import 'package:flutter/material.dart';

import '../../drives/drive_model.dart';

const double sidebarSectionGap = 0;
const double sidebarGutter = 8;
const double sidebarExpandedRightGutter = 4;
const double sidebarRowPadH = 10;
const double sidebarRowHeight = 30;
const double sidebarRowHeightWithSpace = 48;
const double sidebarRailRowHeight = 34;
const double sidebarIconSize = 16;
const double sidebarIconGap = 10;

class SidebarItem {
  final String label;
  final IconData icon;
  final String path;
  final String? key;
  final Color? iconColor;
  final Widget? leading;

  const SidebarItem(
    this.label,
    this.icon,
    this.path, {
    this.key,
    this.iconColor,
    this.leading,
  });
}

class SidebarEntry {
  final String key;
  final SidebarItem item;
  final bool isSelected;
  final bool isMounted;
  final bool opensWhenUnmounted;
  final DriveSpace? space;
  final String? tooltip;
  final ValueChanged<String> onTap;
  final VoidCallback? onMiddleTap;
  final VoidCallback? onOpenOtherPaneNewTab;
  final void Function(List<String> paths, {bool move})? onDropFiles;
  final bool isTagTarget;
  final VoidCallback? onUnmount;
  final void Function(Offset position)? onContextMenu;

  const SidebarEntry({
    required this.key,
    required this.item,
    required this.isSelected,
    this.isMounted = true,
    this.opensWhenUnmounted = false,
    this.space,
    this.tooltip,
    required this.onTap,
    this.onMiddleTap,
    this.onOpenOtherPaneNewTab,
    this.onDropFiles,
    this.isTagTarget = false,
    this.onUnmount,
    this.onContextMenu,
  });
}

class SidebarSection {
  final String id;
  final String title;
  final List<SidebarEntry> entries;

  const SidebarSection({
    required this.id,
    required this.title,
    required this.entries,
  });
}
