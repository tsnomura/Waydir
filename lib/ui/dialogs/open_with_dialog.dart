import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:waydir/ui/icons/waydir_icons.dart';

import '../../core/logging/app_logger.dart';
import '../../core/models/file_entry.dart';
import '../../core/open/open_service.dart';
import '../../features/launchers/launcher_def.dart';
import '../../features/launchers/launcher_registry.dart';
import '../../features/launchers/launcher_runner.dart';
import '../../i18n/strings.g.dart';
import '../theme/app_text_styles.dart';
import '../theme/app_theme.dart';
import '../widgets/app_modal.dart';
import '../widgets/app_text_field.dart';
import '../widgets/app_toggle_chip.dart';
import 'app_chooser_dialog.dart';
import 'dialog.dart';

Future<void> showOpenWithDialog({
  required BuildContext context,
  required FileEntry entry,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.4),
    builder: (ctx) => Center(
      child: Material(
        type: MaterialType.transparency,
        child: OpenWithDialog(entry: entry),
      ),
    ),
  );
}

enum _OpenWithMode { launchers, custom }

class OpenWithDialog extends StatefulWidget {
  final FileEntry entry;
  final List<LauncherDef>? launchers;
  final Directory? launcherDir;
  final Future<String?> Function()? pickExecutable;
  final Future<void> Function(LauncherDef def, List<String> files)? runLauncher;
  final Future<void> Function(String path)? openSystemDialog;
  final bool? showSystemOpenWith;

  const OpenWithDialog({
    super.key,
    required this.entry,
    this.launchers,
    this.launcherDir,
    this.pickExecutable,
    this.runLauncher,
    this.openSystemDialog,
    this.showSystemOpenWith,
  });

  @override
  State<OpenWithDialog> createState() => _OpenWithDialogState();
}

class _OpenWithDialogState extends State<OpenWithDialog> {
  late final List<LauncherDef> _launchers;
  late final String _ext;
  late _OpenWithMode _mode;
  LauncherDef? _selectedLauncher;
  bool _associateExt = false;
  bool _newIsDefault = false;
  bool _nameEdited = false;
  bool _busy = false;
  String? _error;

  late final TextEditingController _filterController;
  late final TextEditingController _cmdController;
  late final TextEditingController _argsController;
  late final TextEditingController _nameController;
  late final TextEditingController _extensionsController;

  @override
  void initState() {
    super.initState();
    _ext = widget.entry.extension.toLowerCase();
    _launchers =
        widget.launchers ?? LauncherRegistry.instance.openLaunchers(count: 1);
    _mode = _launchers.isEmpty ? _OpenWithMode.custom : _OpenWithMode.launchers;
    _selectedLauncher = _initialSelection();

    _filterController = TextEditingController()..addListener(_onFilterChanged);
    _cmdController = TextEditingController()..addListener(_onCmdChanged);
    _argsController = TextEditingController(text: '%FILE%');
    _nameController = TextEditingController()..addListener(_onNameChanged);
    _extensionsController = TextEditingController(
      text: _ext.isNotEmpty ? _ext : LauncherDef.wildcard,
    )..addListener(_onFieldChanged);
  }

  LauncherDef? _initialSelection() {
    if (_launchers.isEmpty) return null;
    for (final launcher in _launchers) {
      if (launcher.matchesExtension(_ext)) return launcher;
    }

    return _launchers.first;
  }

  @override
  void dispose() {
    _filterController.dispose();
    _cmdController.dispose();
    _argsController.dispose();
    _nameController.dispose();
    _extensionsController.dispose();
    super.dispose();
  }

  void _onFilterChanged() {
    final visible = _orderedVisibleLaunchers();
    setState(() {
      if (visible.isEmpty) {
        _selectedLauncher = null;
      } else if (_selectedLauncher == null ||
          !visible.any((l) => l.id == _selectedLauncher!.id)) {
        _selectedLauncher = visible.first;
      }
    });
  }

  void _onCmdChanged() {
    if (!_nameEdited) {
      final suggested = _suggestName(_cleanedCmd());
      if (_nameController.text != suggested) {
        _nameController.value = TextEditingValue(
          text: suggested,
          selection: TextSelection.collapsed(offset: suggested.length),
        );
      }
    }
    setState(() => _error = null);
  }

  void _onNameChanged() {
    final suggested = _suggestName(_cleanedCmd());
    if (_nameController.text != suggested) {
      _nameEdited = _nameController.text.isNotEmpty;
    }
    setState(() {});
  }

  void _onFieldChanged() {
    setState(() => _error = null);
  }

  String _cleanedCmd() {
    final raw = _cmdController.text.trim();
    if (raw.length >= 2 &&
        ((raw.startsWith('"') && raw.endsWith('"')) ||
            (raw.startsWith("'") && raw.endsWith("'")))) {
      return raw.substring(1, raw.length - 1).trim();
    }

    return raw;
  }

  String _suggestName(String cmd) {
    if (cmd.isEmpty) return '';
    final base = p.basenameWithoutExtension(cmd);

    return base.isEmpty ? cmd : base;
  }

  List<String> _parsedExtensions() => _extensionsController.text
      .split(',')
      .map((e) => e.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), ''))
      .where((e) => e.isNotEmpty)
      .toList();

  List<String> _parsedArgs() => _argsController.text
      .split('\n')
      .map((a) => a.trim())
      .where((a) => a.isNotEmpty)
      .toList();

  (List<LauncherDef>, List<LauncherDef>) _groupedLaunchers() {
    final query = _filterController.text.trim().toLowerCase();
    final matching = <LauncherDef>[];
    final others = <LauncherDef>[];
    for (final launcher in _launchers) {
      if (query.isNotEmpty) {
        final hits =
            launcher.name.toLowerCase().contains(query) ||
            launcher.cmd.toLowerCase().contains(query) ||
            launcher.extensions.any((e) => e.toLowerCase().contains(query));
        if (!hits) continue;
      }
      if (launcher.matchesExtension(_ext)) {
        matching.add(launcher);
      } else {
        others.add(launcher);
      }
    }

    return (matching, others);
  }

  List<LauncherDef> _orderedVisibleLaunchers() {
    final (matching, others) = _groupedLaunchers();

    return [...matching, ...others];
  }

  bool _canAssociate(LauncherDef launcher) {
    if (launcher.matchesExtension(_ext)) return false;
    if (_ext.isEmpty && launcher.isDefault) return false;

    return true;
  }

  bool get _canConfirm {
    if (_busy) return false;
    if (_mode == _OpenWithMode.launchers) {
      return _selectedLauncher != null;
    }
    if (_cleanedCmd().isEmpty) return false;
    if (_parsedExtensions().isEmpty) return false;

    return true;
  }

  Future<void> _browse() async {
    final picked =
        await (widget.pickExecutable?.call() ?? _pickExecutableFile());
    if (!mounted || picked == null || picked.trim().isEmpty) return;
    _cmdController.text = picked.trim();
    if (!_nameEdited) {
      _nameController.text = _suggestName(_cleanedCmd());
    }
  }

  Future<String?> _pickExecutableFile() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: t.openWith.browseTitle,
      type: FileType.any,
      lockParentWindow: true,
    );

    return result?.files.single.path;
  }

  Future<void> _executeLauncher(LauncherDef def) async {
    final runner = widget.runLauncher;
    if (runner != null) {
      await runner(def, [widget.entry.realPath]);

      return;
    }
    await LauncherRunner.run(def, files: [widget.entry.realPath]);
  }

  Future<void> _confirm() async {
    if (!_canConfirm) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var failedName = '';
    try {
      if (_mode == _OpenWithMode.launchers) {
        final launcher = _selectedLauncher!;
        failedName = launcher.name;
        await _executeLauncher(launcher);
        if (_associateExt && _canAssociate(launcher)) {
          final targetExt = _ext.isNotEmpty ? _ext : LauncherDef.wildcard;
          await LauncherRegistry.instance.addExtension(
            launcher.id,
            targetExt,
            dir: widget.launcherDir,
          );
        }
      } else {
        final cmd = _cleanedCmd();
        final args = _parsedArgs();
        final exts = _parsedExtensions();
        final rawName = _nameController.text.trim();
        final name = rawName.isEmpty ? _suggestName(cmd) : rawName;
        failedName = name;
        final adhoc = LauncherDef(
          id: '_adhoc',
          name: name,
          context: LauncherContext.open,
          extensions: exts.isEmpty
              ? const {LauncherDef.wildcard}
              : exts.toSet(),
          cmd: cmd,
          args: args,
          isDefault: false,
        );
        await _executeLauncher(adhoc);
        await _registerLauncher(adhoc, exts);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e, st) {
      log.error(
        'open-with',
        'failed to open selected app',
        error: e,
        stack: st,
      );
      if (mounted) {
        setState(() {
          _busy = false;
          _error = t.openWith.failed(app: failedName);
        });
      }
    }
  }

  Future<void> _registerLauncher(LauncherDef adhoc, List<String> exts) async {
    final effectiveArgs = adhoc.args.isEmpty ? const ['%FILE%'] : adhoc.args;
    LauncherDef? existing;
    for (final l in _launchers) {
      if (l.cmd == adhoc.cmd && _sameArgs(l.args, effectiveArgs)) {
        existing = l;
        break;
      }
    }
    if (existing != null) {
      for (final ext in exts) {
        if (existing.matchesExtension(ext)) continue;
        await LauncherRegistry.instance.addExtension(
          existing.id,
          ext,
          dir: widget.launcherDir,
        );
      }

      return;
    }
    await LauncherRegistry.instance.saveNew(
      name: adhoc.name,
      extensions: exts,
      cmd: adhoc.cmd,
      args: adhoc.args,
      isDefault: _newIsDefault && !exts.contains(LauncherDef.wildcard),
      dir: widget.launcherDir,
    );
  }

  static bool _sameArgs(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }

    return true;
  }

  void _openSystemDialog() {
    final entry = widget.entry;
    final navigator = Navigator.of(context);
    navigator.pop();
    final handler = widget.openSystemDialog;
    if (handler != null) {
      unawaited(handler(entry.realPath));

      return;
    }
    if (OpenService.hasSystemOpenWithDialog) {
      unawaited(OpenService.systemOpenWithDialog(entry.realPath));

      return;
    }
    unawaited(showAppChooserDialog(context: navigator.context, entry: entry));
  }

  KeyEventResult _handleLauncherKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _mode != _OpenWithMode.launchers) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final visible = _orderedVisibleLaunchers();
    if (visible.isEmpty) return KeyEventResult.handled;
    final currentIdx = _selectedLauncher == null
        ? -1
        : visible.indexWhere((l) => l.id == _selectedLauncher!.id);
    final nextIdx = key == LogicalKeyboardKey.arrowDown
        ? (currentIdx + 1) % visible.length
        : (currentIdx <= 0 ? visible.length - 1 : currentIdx - 1);
    setState(() => _selectedLauncher = visible[nextIdx]);

    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final showSystem = widget.showSystemOpenWith ?? true;

    return DialogKeyBindings(
      onConfirm: _canConfirm ? _confirm : null,
      onCancel: () => Navigator.of(context).pop(),
      child: AppModal(
        icon: WaydirIconsRegular.appWindow,
        title: t.openWith.title,
        width: 480,
        padding: const EdgeInsets.all(16),
        onClose: () => Navigator.of(context).pop(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t.openWith.subtitle(name: widget.entry.name),
              style: context.txt.captionSmall.copyWith(
                color: AppColors.fgMuted,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            if (_launchers.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: AppToggleChip(
                      label: t.openWith.modeLaunchers,
                      selected: _mode == _OpenWithMode.launchers,
                      onTap: () => setState(() {
                        _mode = _OpenWithMode.launchers;
                        _error = null;
                      }),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: AppToggleChip(
                      label: t.openWith.modeCustom,
                      selected: _mode == _OpenWithMode.custom,
                      onTap: () => setState(() {
                        _mode = _OpenWithMode.custom;
                        _error = null;
                      }),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (_mode == _OpenWithMode.launchers)
              ..._buildLaunchersContent()
            else
              ..._buildCustomContent(),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: context.txt.captionSmall.copyWith(
                  color: AppColors.danger,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                if (showSystem)
                  Flexible(
                    child: _TextButton(
                      label: t.openWith.systemDialog,
                      onTap: _openSystemDialog,
                    ),
                  ),
                const Spacer(),
                _TextButton(
                  label: t.dialog.cancel,
                  onTap: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 8),
                _PrimaryButton(
                  label: t.openWith.open,
                  enabled: _canConfirm,
                  onTap: _confirm,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildLaunchersContent() {
    final (matching, others) = _groupedLaunchers();
    final sections = <Widget>[];

    void addSection(String title, List<LauncherDef> list) {
      if (list.isEmpty) return;
      sections.add(_SectionHeader(title));
      for (final launcher in list) {
        sections.add(
          _LauncherTile(
            launcher: launcher,
            selected: _selectedLauncher?.id == launcher.id,
            onTap: () => setState(() {
              _selectedLauncher = launcher;
              _error = null;
            }),
            onDoubleTap: _confirm,
          ),
        );
      }
    }

    addSection(
      _ext.isNotEmpty
          ? t.openWith.matchingLaunchers(ext: '.$_ext')
          : t.openWith.matchingAllLaunchers,
      matching,
    );
    addSection(t.openWith.otherLaunchers, others);

    final selected = _selectedLauncher;
    final canAssociate = selected != null && _canAssociate(selected);

    return [
      Focus(
        skipTraversal: true,
        onKeyEvent: _handleLauncherKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(
              controller: _filterController,
              autofocus: true,
              hintText: t.openWith.filterHint,
              onSubmitted: (_) => _confirm(),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
      Flexible(
        child: sections.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  t.openWith.noLaunchersMatch,
                  style: context.txt.body.copyWith(color: AppColors.fgMuted),
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: sections,
                ),
              ),
      ),
      if (canAssociate) ...[
        const SizedBox(height: 12),
        _CheckboxRow(
          value: _associateExt,
          label: _ext.isNotEmpty
              ? t.openWith.associateExt(ext: '.$_ext')
              : t.openWith.associateAll,
          onChanged: (v) => setState(() => _associateExt = v),
        ),
      ],
    ];
  }

  List<Widget> _buildCustomContent() {
    final s = t.preferences.launchers;
    final hasWildcard = _parsedExtensions().contains(LauncherDef.wildcard);

    return [
      Flexible(
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _FieldLabel(s.cmdLabel),
              Row(
                children: [
                  Expanded(
                    child: AppTextField(
                      controller: _cmdController,
                      autofocus: _mode == _OpenWithMode.custom,
                      hintText: t.openWith.cmdHint,
                      onSubmitted: (_) => _confirm(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _SecondaryButton(label: t.openWith.browse, onTap: _browse),
                ],
              ),
              const SizedBox(height: 12),
              _FieldLabel(s.argsLabel),
              TextField(
                controller: _argsController,
                minLines: 2,
                maxLines: 4,
                style: context.txt.code,
                decoration: appInputDecoration(hintText: '%FILE%'),
              ),
              const SizedBox(height: 4),
              Text(t.openWith.argsHint, style: context.txt.caption),
              const SizedBox(height: 12),
              Text(t.openWith.autoRegisterHint, style: context.txt.muted),
              const SizedBox(height: 12),
              _FieldLabel(s.nameLabel),
              AppTextField(
                controller: _nameController,
                hintText: _suggestName(_cleanedCmd()),
                onSubmitted: (_) => _confirm(),
              ),
              const SizedBox(height: 12),
              _FieldLabel(s.extensionsLabel),
              AppTextField(
                controller: _extensionsController,
                hintText: s.extensionsOpenHint,
                onSubmitted: (_) => _confirm(),
              ),
              const SizedBox(height: 10),
              if (hasWildcard)
                Text(s.wildcardNoDefault, style: context.txt.muted)
              else
                _CheckboxRow(
                  value: _newIsDefault,
                  label: s.defaultLabel,
                  onChanged: (v) => setState(() => _newIsDefault = v),
                ),
            ],
          ),
        ),
      ),
    ];
  }
}

class _FieldLabel extends StatelessWidget {
  final String text;
  const _FieldLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(text, style: context.txt.fieldLabel),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4, left: 4),
      child: Text(
        title.toUpperCase(),
        style: context.txt.captionSmall.copyWith(
          color: AppColors.fgMuted,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _LauncherTile extends StatefulWidget {
  final LauncherDef launcher;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;

  const _LauncherTile({
    required this.launcher,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
  });

  @override
  State<_LauncherTile> createState() => _LauncherTileState();
}

class _LauncherTileState extends State<_LauncherTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final l = widget.launcher;
    final bg = widget.selected
        ? AppColors.accent.withValues(alpha: 0.18)
        : _hovered
        ? AppColors.bgHoverStrong
        : Colors.transparent;
    final exts = [
      for (final e in l.extensions) e == LauncherDef.wildcard ? e : '.$e',
    ].join(', ');
    final detail = exts.isEmpty
        ? l.cmd
        : '$exts — ${l.cmd} ${l.args.join(' ')}'.trim();

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onDoubleTap: widget.onDoubleTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.zero),
          child: Row(
            children: [
              Icon(
                WaydirIconsRegular.appWindow,
                size: 16,
                color: widget.selected ? AppColors.accent : AppColors.fgMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.name,
                      overflow: TextOverflow.ellipsis,
                      style: context.txt.body,
                    ),
                    Text(
                      detail,
                      overflow: TextOverflow.ellipsis,
                      style: context.txt.caption.copyWith(
                        color: AppColors.fgMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (l.isDefault) ...[
                const SizedBox(width: 8),
                Text(
                  t.openWith.defaultBadge,
                  style: context.txt.captionSmall.copyWith(
                    color: AppColors.accent,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CheckboxRow extends StatelessWidget {
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;

  const _CheckboxRow({
    required this.value,
    required this.label,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => onChanged(!value),
      behavior: HitTestBehavior.opaque,
      child: Row(
        children: [
          Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: value ? AppColors.accent : Colors.transparent,
              borderRadius: BorderRadius.zero,
              border: Border.all(
                color: value ? AppColors.accent : AppColors.borderColor,
              ),
            ),
            child: value
                ? const Icon(
                    WaydirIconsBold.check,
                    size: 11,
                    color: Colors.white,
                  )
                : null,
          ),
          const SizedBox(width: 8),
          Flexible(child: Text(label, style: context.txt.body)),
        ],
      ),
    );
  }
}

class _SecondaryButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  const _SecondaryButton({required this.label, required this.onTap});

  @override
  State<_SecondaryButton> createState() => _SecondaryButtonState();
}

class _SecondaryButtonState extends State<_SecondaryButton> {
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: _hovered ? AppColors.bgHoverStrong : AppColors.bgInput,
            borderRadius: BorderRadius.zero,
            border: Border.all(color: AppColors.borderColor),
          ),
          child: Text(widget.label, style: context.txt.body),
        ),
      ),
    );
  }
}

class _TextButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  const _TextButton({required this.label, required this.onTap});

  @override
  State<_TextButton> createState() => _TextButtonState();
}

class _TextButtonState extends State<_TextButton> {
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: _hovered ? AppColors.bgHoverStrong : Colors.transparent,
            borderRadius: BorderRadius.zero,
          ),
          child: Text(
            widget.label,
            style: context.txt.body,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatefulWidget {
  final String label;
  final bool enabled;
  final VoidCallback onTap;
  const _PrimaryButton({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  @override
  State<_PrimaryButton> createState() => _PrimaryButtonState();
}

class _PrimaryButtonState extends State<_PrimaryButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: GestureDetector(
          onTap: enabled ? widget.onTap : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: _hovered && enabled
                  ? AppColors.accent.withValues(alpha: 0.18)
                  : AppColors.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.zero,
              border: Border.all(color: AppColors.accent),
            ),
            child: Text(
              widget.label,
              style: context.txt.rowEmphasis.copyWith(color: AppColors.accent),
            ),
          ),
        ),
      ),
    );
  }
}
