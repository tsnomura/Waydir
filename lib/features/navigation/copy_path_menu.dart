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
