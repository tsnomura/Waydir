import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:signals/signals_flutter.dart';

import '../../../core/models/file_entry.dart';
import '../../../i18n/strings.g.dart';
import '../../../ui/theme/app_theme.dart';
import '../../../ui/icons/waydir_icons.dart';
import '../../../utils/cancel_token.dart';
import '../code_editor.dart';
import '../quick_look_common.dart';
import 'generator_def.dart';
import 'generator_page_controller.dart';
import 'generator_registry.dart';
import 'generator_runner.dart';

class GeneratorPreview extends StatelessWidget {
  final FileEntry entry;
  final GeneratorPageController page;
  final Signal<bool> editorActive;
  final ScrollController? scrollController;
  final bool pageBar;
  final BoxFit fit;

  const GeneratorPreview({
    super.key,
    required this.entry,
    required this.page,
    required this.editorActive,
    this.scrollController,
    this.pageBar = true,
    this.fit = BoxFit.contain,
  });

  @override
  Widget build(BuildContext context) {
    return AsyncRetain<int>(
      cacheKey: '${entry.realPath}|${entry.modifiedMs}|${entry.size}',
      loader: () => GeneratorRunner.resolvePageCount(entry),
      loading: const QlCentered.spinner(),
      builder: (pageCount) => _GeneratorPreviewBody(
        entry: entry,
        page: page,
        pageCount: pageCount,
        editorActive: editorActive,
        scrollController: scrollController,
        pageBar: pageBar,
        fit: fit,
      ),
    );
  }
}

class _GeneratorPreviewBody extends StatefulWidget {
  final FileEntry entry;
  final GeneratorPageController page;
  final int pageCount;
  final Signal<bool> editorActive;
  final ScrollController? scrollController;
  final bool pageBar;
  final BoxFit fit;

  const _GeneratorPreviewBody({
    required this.entry,
    required this.page,
    required this.pageCount,
    required this.editorActive,
    this.scrollController,
    this.pageBar = true,
    this.fit = BoxFit.contain,
  });

  @override
  State<_GeneratorPreviewBody> createState() => _GeneratorPreviewBodyState();
}

class _GeneratorPreviewBodyState extends State<_GeneratorPreviewBody> {
  var _cancel = CancelToken();

  @override
  void initState() {
    super.initState();
    _prefetchRemainingPages();
  }

  @override
  void didUpdateWidget(covariant _GeneratorPreviewBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.realPath != widget.entry.realPath ||
        oldWidget.entry.modifiedMs != widget.entry.modifiedMs ||
        oldWidget.entry.size != widget.entry.size) {
      _cancel.cancel();
      _cancel = CancelToken();
      _prefetchRemainingPages();
    }
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }

  // Runs every page's generator ahead of time in the background, so paging
  // through an mp4/pdf-style preview doesn't wait on ffmpeg/mutool per page.
  // Sequential rather than concurrent to avoid bursting helper processes at
  // once; GeneratorRunner.preview's in-flight memoization and on-disk cache
  // mean this never duplicates whatever page is already being fetched
  // on-demand for the currently displayed position.
  Future<void> _prefetchRemainingPages() async {
    if (widget.pageCount <= 1) return;
    final cancel = _cancel;
    final entry = widget.entry;
    for (var i = 0; i < widget.pageCount; i++) {
      if (cancel.isCancelled) return;
      final path = await GeneratorRunner.preview(
        entry,
        position: i,
        cancel: cancel,
      );
      if (path != null && !cancel.isCancelled) await _warm(path);
    }
  }

  Future<String?> _loadPage(int position) async {
    final path = await GeneratorRunner.preview(
      widget.entry,
      position: position,
      cancel: _cancel,
    );
    if (path != null) await _warm(path);

    return path;
  }

  // Decodes a fresh frame into Flutter's image cache before it's shown, so
  // swapping to it doesn't spend its first frames decoding (a visible gap
  // on top of the generation hold). A failed decode is swallowed: the frame
  // simply isn't cached, and Image.file's error view takes over.
  Future<void> _warm(String path) async {
    final def = GeneratorRegistry.instance.forExtension(
      widget.entry.extension,
      GeneratorUse.quickLook,
    );
    if (def != null && def.textOutput) return;
    if (!mounted) return;
    try {
      await precacheImage(FileImage(File(path)), context, onError: (_, _) {});
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    widget.page.pageCount = widget.pageCount;

    return SignalBuilder(
      builder: (context) {
        final position = widget.page.position.value.clamp(
          0,
          widget.pageCount - 1,
        );

        return Container(
          color: AppColors.bg,
          alignment: Alignment.center,
          child: Stack(
            children: [
              Positioned.fill(
                child: AsyncRetain<String?>(
                  cacheKey:
                      '${widget.entry.realPath}|${widget.entry.modifiedMs}|'
                      '${widget.entry.size}|$position',
                  holdKey:
                      '${widget.entry.realPath}|${widget.entry.modifiedMs}|'
                      '${widget.entry.size}',
                  loader: () => _loadPage(position),
                  loading: const QlCentered.spinner(),
                  builder: (path) {
                    if (path == null) {
                      return QlCentered(
                        icon: WaydirIconsRegular.file,
                        message: t.quickLook.noPreview,
                      );
                    }

                    final def = GeneratorRegistry.instance.forExtension(
                      widget.entry.extension,
                      GeneratorUse.quickLook,
                    );
                    if (def != null && def.textOutput) {
                      return _GeneratorText(
                        path: path,
                        def: def,
                        editorActive: widget.editorActive,
                        scrollController: widget.scrollController,
                      );
                    }

                    return Image.file(
                      File(path),
                      fit: widget.fit,
                      errorBuilder: (_, _, _) => QlCentered(
                        icon: WaydirIconsRegular.file,
                        message: t.quickLook.noPreview,
                      ),
                    );
                  },
                ),
              ),
              if (widget.pageBar && widget.pageCount > 1)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 10,
                  child: GeneratorPageBar(
                    page: widget.page,
                    pageCount: widget.pageCount,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The centered prev / position / next row that multi-page previews (the
/// generator thumbnails and the in-app video) overlay at the bottom of their
/// frame.
class GeneratorPageBar extends StatelessWidget {
  final GeneratorPageController page;
  final int pageCount;

  const GeneratorPageBar({
    super.key,
    required this.page,
    required this.pageCount,
  });

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final position = page.position.value.clamp(0, pageCount - 1);

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _PageButton(
              icon: WaydirIconsRegular.caretLeft,
              enabled: position > 0,
              onTap: page.prev,
            ),
            const SizedBox(width: 8),
            QlHudChip(text: '${position + 1} / $pageCount'),
            const SizedBox(width: 8),
            _PageButton(
              icon: WaydirIconsRegular.caretRight,
              enabled: position < pageCount - 1,
              onTap: page.next,
            ),
          ],
        );
      },
    );
  }
}

class _GeneratorText extends StatelessWidget {
  final String path;
  final GeneratorDef def;
  final Signal<bool> editorActive;
  final ScrollController? scrollController;

  const _GeneratorText({
    required this.path,
    required this.def,
    required this.editorActive,
    this.scrollController,
  });

  @override
  Widget build(BuildContext context) {
    return AsyncRetain<String>(
      cacheKey: '$path|${def.textFrom}',
      loader: () async => def.trimText(
        utf8.decode(await File(path).readAsBytes(), allowMalformed: true),
      ),
      loading: const QlCentered.spinner(),
      builder: (text) => CodeEditor(
        key: ValueKey(path),
        path: path,
        extension: 'txt',
        initial: text,
        editorActive: editorActive,
        verticalScrollController: scrollController,
        readOnly: true,
      ),
    );
  }
}

class _PageButton extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  const _PageButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: AppColors.bgSurface.withValues(alpha: 0.9),
            border: Border.all(color: AppColors.borderColor),
          ),
          alignment: Alignment.center,
          child: Icon(
            icon,
            size: 14,
            color: enabled ? AppColors.fg : AppColors.fgSubtle,
          ),
        ),
      ),
    );
  }
}
