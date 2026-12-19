import 'package:flutter/material.dart';
import 'package:signals/signals_flutter.dart';
import 'package:waydir/ui/icons/waydir_icons.dart';

import '../../../core/models/file_operation.dart';
import '../../../i18n/strings.g.dart';
import '../../../ui/theme/app_text_styles.dart';
import '../../../ui/theme/app_theme.dart';
import '../../operations/operation_store.dart';
import '../../operations/operations_panel.dart';
import 'sidebar_models.dart';

class SidebarOperationsButton extends StatefulWidget {
  final OperationStore operationStore;
  final bool collapsed;

  const SidebarOperationsButton({
    super.key,
    required this.operationStore,
    this.collapsed = false,
  });

  @override
  State<SidebarOperationsButton> createState() =>
      _SidebarOperationsButtonState();
}

class _SidebarOperationsButtonState extends State<SidebarOperationsButton> {
  bool _hovered = false;

  void _openPanel() {
    final box = context.findRenderObject() as RenderBox;
    final offset = box.localToGlobal(Offset(box.size.width + 6, 0));
    showOperationsPanel(
      context: context,
      position: offset,
      operationStore: widget.operationStore,
    );
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final tasks = widget.operationStore.tasks.value;
        final active = tasks.where(_isActiveTask).firstOrNull;
        if (active == null) return _buildIdle(context);

        final activeCount = widget.operationStore.activeCount.value;
        final progress = active.progress.clamp(0.0, 1.0).toDouble();
        final progressText = '${(progress * 100).round()}%';

        if (widget.collapsed) {
          return Tooltip(
            message: '${t.toolbar.operations} · $progressText',
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                onTap: _openPanel,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: AppColors.accent.withValues(
                      alpha: _hovered ? 0.22 : 0.14,
                    ),
                    borderRadius: BorderRadius.zero,
                    border: Border.all(
                      color: AppColors.accent.withValues(alpha: 0.42),
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 23,
                        height: 23,
                        child: CircularProgressIndicator(
                          value: active.totalFiles > 0 ? progress : null,
                          strokeWidth: 2,
                          backgroundColor: AppColors.bgInput,
                          valueColor: AlwaysStoppedAnimation(AppColors.accent),
                        ),
                      ),
                      Icon(
                        _operationIcon(active),
                        size: 12,
                        color: AppColors.fgAccent,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        return Tooltip(
          message: t.toolbar.operations,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              onTap: _openPanel,
              behavior: HitTestBehavior.opaque,
              child: Container(
                constraints: const BoxConstraints(minHeight: 38),
                padding: const EdgeInsets.symmetric(
                  horizontal: sidebarRowPadH,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(
                    alpha: _hovered ? 0.18 : 0.11,
                  ),
                  borderRadius: BorderRadius.zero,
                  border: Border.all(
                    color: AppColors.accent.withValues(alpha: 0.42),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _operationIcon(active),
                          size: sidebarIconSize,
                          color: AppColors.fgAccent,
                        ),
                        const SizedBox(width: sidebarIconGap),
                        Expanded(
                          child: Text(
                            TaskLabel.title(active),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.txt.rowEmphasis.copyWith(
                              color: AppColors.fg,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          activeCount > 1
                              ? '$progressText · $activeCount'
                              : progressText,
                          style: context.txt.caption.copyWith(
                            color: AppColors.fgAccent,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.zero,
                      child: LinearProgressIndicator(
                        value: active.totalFiles > 0 ? progress : null,
                        minHeight: 3,
                        backgroundColor: AppColors.bgInput,
                        valueColor: AlwaysStoppedAnimation(AppColors.accent),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildIdle(BuildContext context) {
    final color = _hovered ? AppColors.fg : AppColors.fgMuted;

    if (widget.collapsed) {
      return Tooltip(
        message: t.toolbar.operations,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: _openPanel,
            behavior: HitTestBehavior.opaque,
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: _hovered ? AppColors.bgHover : Colors.transparent,
                borderRadius: BorderRadius.zero,
              ),
              child: Center(
                child: Icon(
                  WaydirIconsRegular.clockClockwise,
                  size: 14,
                  color: color,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: t.toolbar.operations,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: _openPanel,
          behavior: HitTestBehavior.opaque,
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
                  WaydirIconsRegular.clockClockwise,
                  size: sidebarIconSize,
                  color: color,
                ),
                const SizedBox(width: sidebarIconGap),
                Expanded(
                  child: Text(
                    t.toolbar.operations,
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

  static bool _isActiveTask(FileTask task) {
    return task.status == TaskStatus.queued ||
        task.status == TaskStatus.preparing ||
        task.status == TaskStatus.waitingConflicts ||
        task.status == TaskStatus.running ||
        task.status == TaskStatus.cancelling;
  }

  static IconData _operationIcon(FileTask? task) {
    if (task == null) return WaydirIconsRegular.clockClockwise;
    if (task.status == TaskStatus.waitingConflicts) {
      return WaydirIconsRegular.warning;
    }

    return switch (task.type) {
      TaskType.copy => WaydirIconsRegular.copy,
      TaskType.move => WaydirIconsRegular.arrowRight,
      TaskType.delete => WaydirIconsRegular.trash,
      TaskType.trash => WaydirIconsRegular.trashSimple,
      TaskType.trashRestore => WaydirIconsRegular.arrowCounterClockwise,
      TaskType.trashDelete => WaydirIconsRegular.trash,
      TaskType.extract => WaydirIconsRegular.archive,
      TaskType.compress => WaydirIconsRegular.fileZip,
      TaskType.archiveEdit => WaydirIconsRegular.archive,
      TaskType.plugin => WaydirIconsRegular.gearSix,
    };
  }
}
