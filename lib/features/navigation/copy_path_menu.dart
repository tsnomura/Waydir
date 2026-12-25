import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/terminal/display_path.dart';
import '../../i18n/strings.g.dart';
import '../../ui/icons/waydir_icons.dart';
import '../../ui/overlays/context_menu.dart';

List<ContextMenuItem> copyPathMenuItems(String path) => [
  ContextMenuItem(
    icon: WaydirIconsRegular.copy,
    label: t.menu.copyPath,
    action: 'copy_path',
  ),
  if (DisplayPath.hasAlternate(path))
    ContextMenuItem(
      icon: WaydirIconsRegular.copy,
      label: DisplayPath.usesBash
          ? t.menu.copyWindowsPath
          : t.menu.copyBashPath,
      action: 'copy_path_alternate',
    ),
];

Widget pathFieldContextMenu(BuildContext context, EditableTextState field) {
  final items = [...field.contextMenuButtonItems];
  final value = field.textEditingValue;
  final other = value.selection.isValid
      ? DisplayPath.otherSpelling(value.selection.textInside(value.text).trim())
      : null;
  if (other != null) {
    final copy = items.indexWhere(
      (item) => item.type == ContextMenuButtonType.copy,
    );
    items.insert(
      copy + 1,
      ContextMenuButtonItem(
        label: other.bash ? t.menu.copyBashPath : t.menu.copyWindowsPath,
        onPressed: () {
          Clipboard.setData(ClipboardData(text: other.path));
          field.hideToolbar();
        },
      ),
    );
  }

  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: field.contextMenuAnchors,
    buttonItems: items,
  );
}
