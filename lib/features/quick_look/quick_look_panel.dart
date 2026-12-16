import 'dart:async';

import 'package:flutter/material.dart';
import 'package:signals/signals_flutter.dart';

import '../../core/models/file_entry.dart';
import '../../features/navigation/navigation_store.dart';
import '../../i18n/strings.g.dart';
import '../../ui/overlays/toast.dart';
import '../../ui/theme/app_theme.dart';
import 'code_editor.dart';
import 'generators/generator_page_controller.dart';
import 'player/in_app_video.dart';
import 'player/playback_registry.dart';
import 'player/quick_look_playback_controller.dart';
import 'quick_look_content.dart';
import 'quick_look_find.dart';
import 'quick_look_links.dart';
import 'quick_look_reload.dart';
import 'rendered_source.dart';

typedef QuickLookCloseGuard = Future<bool> Function();

class QuickLookPanel extends StatefulWidget {
  final NavigationStore store;
  final VoidCallback onClose;
  final ValueChanged<QuickLookCloseGuard?> onRegisterCloseGuard;

  const QuickLookPanel({
    super.key,
    required this.store,
    required this.onClose,
    required this.onRegisterCloseGuard,
  });

  @override
  State<QuickLookPanel> createState() => _QuickLookPanelState();
}

class _QuickLookPanelState extends State<QuickLookPanel>
    with WidgetsBindingObserver {
  final _editorController = CodeEditorController();
  final _editorActive = signal(false);
  final _contentScroll = ScrollController();
  final _generatorPage = GeneratorPageController();
  final _video = InAppVideoPlayer();
  late final _playback = QuickLookPlaybackController(video: _video);
  bool _compact = true;
  bool _showInfo = true;
  bool _rendered = true;
  bool _pendingSearch = false;
  bool _showingRendered = false;
  late final void Function() _findReadySub;
  String? _presentationKey;
  final _links = QuickLookLinkHistory();
  late final _reload = QuickLookReloadController(
    editorController: _editorController,
    onReloadSkipped: _showReloadSkipped,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _generatorPage.onManualChange = _playback.onManualPageChange;
    PlaybackRegistry.instance.register(_playback, panel: true);
    final entry = _resolveEntry();
    _compact = defaultCompactFor(entry);
    _presentationKey = entry?.realPath;
    _findReadySub = _editorController.findReady.subscribe((ready) {
      if (!ready || !mounted) return;
      setState(() {});
      if (!_pendingSearch) return;
      _pendingSearch = false;
      final find = _editorController.find;
      if (find == null) return;
      find.findMode();
    });
    widget.onRegisterCloseGuard(_confirmClose);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PlaybackRegistry.instance.unregister(_playback);
    widget.onRegisterCloseGuard(null);
    _reload.dispose();
    _playback.dispose();
    unawaited(_video.dispose());
    _findReadySub();
    _editorActive.dispose();
    _editorController.dispose();
    _contentScroll.dispose();
    _generatorPage.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _playback.stopForLifecycle();
  }

  FileEntry? _resolveEntry() {
    final cursor = widget.store.cursorEntry.value;

    return cursor?.ghostOf ?? cursor;
  }

  Future<bool> _confirmClose() async {
    if (!mounted) return true;
    if (!_editorController.dirty.value) return true;
    final choice = await confirmUnsavedChanges(
      context,
      t.quickLook.unsavedMessage,
    );
    if (!mounted || choice == UnsavedChoice.cancel) return false;
    if (choice == UnsavedChoice.save) return await _editorController.save();

    return true;
  }

  void _showReloadSkipped() {
    if (!mounted) return;
    showToast(context: context, message: t.quickLook.reloadSkipped);
  }

  void _requestReload() => unawaited(_reload.request(context));

  Future<void> _openLink(String path) async {
    final target = await loadLinkTarget(path);
    if (!mounted) return;
    if (target == null) {
      showToast(
        context: context,
        message: t.quickLook.linkNotFound(path: path),
      );

      return;
    }
    setState(() => _links.push(target));
  }

  Future<void> _goBack() async {
    if (!_links.canGoBack) return;
    if (!await confirmLeaveEditor(context, _editorController) || !mounted) {
      return;
    }
    setState(_links.back);
  }

  void _toggleRendered() {
    if (!_rendered) {
      final find = _editorController.find;
      if (find != null && find.value != null) find.close();
    }
    setState(() => _rendered = !_rendered);
  }

  void _openSearch() {
    final find = _editorController.find;
    if (find != null) {
      if (find.value == null) {
        find.findMode();
      } else {
        find.close();
      }
      return;
    }
    if (!_showingRendered) return;
    _pendingSearch = true;
    setState(() => _rendered = false);
  }

  void _onSearchTap() {
    if (_editorController.find != null) {
      _openSearch();
      return;
    }
    _toggleRendered();
    _openSearch();
  }

  void _setCompact(bool value) {
    if (_compact == value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _compact == value) return;
      setState(() => _compact = value);
    });
  }

  void _syncPresentation(FileEntry? entry) {
    final key = entry?.realPath;
    if (_presentationKey == key) return;
    _presentationKey = key;
    _pendingSearch = false;
    _rendered = true;
    _generatorPage.reset();
    _setCompact(defaultCompactFor(entry));
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (_) {
        final entry = _links.resolve(_resolveEntry());
        _syncPresentation(entry);
        _reload.watch(entry);
        _reload.revision.value;
        final shown = _reload.shown(entry);
        final renderable = shown != null && RenderedSource.available(shown);
        _showingRendered = renderable && _rendered;
        _playback.sync(
          entry,
          _generatorPage,
          blocked: false,
          generation: _reload.generation,
        );

        return Stack(
          children: [
            Column(
              children: [
                QuickLookHeader(
                  entry: entry,
                  compact: _compact,
                  showInfo: _showInfo,
                  onToggleInfo: () => setState(() => _showInfo = !_showInfo),
                  onClose: widget.onClose,
                  editorController: _editorController,
                  rendered: _rendered,
                  onToggleRenderedView: renderable ? _toggleRendered : null,
                  onSearch: _onSearchTap,
                  onReload: QuickLookReloadController.canReload(entry)
                      ? _requestReload
                      : null,
                  onBack: _links.canGoBack ? _goBack : null,
                ),
                Container(height: 1, color: AppColors.bgDivider),
                Expanded(
                  child: QuickLookBody(
                    key: ValueKey('qlp#${_reload.generation}'),
                    entry: shown,
                    editorActive: _editorActive,
                    editorController: _editorController,
                    showInfo: _showInfo,
                    onCompactChanged: _setCompact,
                    rendered: _rendered,
                    scrollController: _contentScroll,
                    generatorPage: _generatorPage,
                    playback: _playback,
                    onOpenLink: _openLink,
                  ),
                ),
              ],
            ),
            Positioned(
              top: 47,
              right: 14,
              child: QuickLookFindPopup(controller: _editorController),
            ),
          ],
        );
      },
    );
  }
}
