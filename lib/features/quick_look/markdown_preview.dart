import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/models/file_entry.dart';
import '../../core/platform/platform_paths.dart';
import '../../i18n/strings.g.dart';
import '../../ui/theme/app_theme.dart';
import '../../ui/theme/app_text_styles.dart';
import '../../ui/widgets/markdown_body_view.dart';
import '../files/pdf_thumbnail_cache.dart';
import 'markdown_generated.dart';
import 'quick_look_common.dart';
import 'quick_look_io.dart';
import 'quick_look_links.dart';

/// Rendered Markdown preview. Read-only; switching to the source editor is
/// handled by the QuickLook header toggle, which routes back to [CodeEditor].
class MarkdownPreview extends StatelessWidget {
  final FileEntry entry;
  final ValueChanged<String>? onOpenLink;

  const MarkdownPreview({super.key, required this.entry, this.onOpenLink});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.bg,
      child: AsyncRetain<Probe>(
        cacheKey: entry.realPath,
        loader: () => probeFile(entry),
        loading: const QlCentered.spinner(),
        builder: (res) {
          if (res.kind != QlKind.text) {
            return QlCentered(message: res.note ?? t.quickLook.noPreview);
          }

          return _RenderedMarkdown(
            key: ValueKey(entry.realPath),
            text: res.text,
            basePath: entry.realPath,
            onOpenLink: onOpenLink,
          );
        },
      ),
    );
  }
}

final _mdImage = RegExp(r'!\[[^\]]*\]\(\s*(\S+?)\s*(?:"[^"]*")?\)');

/// Markdown image targets that point at the network, normalised the same way
/// the parser will (drop any `#WxH` dimension suffix, round-trip through [Uri])
/// so prefetched bytes are found again by [_MarkdownPreviewBody._buildImage].
Set<String> _remoteImageUrls(String md) {
  final urls = <String>{};
  for (final m in _mdImage.allMatches(md)) {
    final raw = m.group(1);
    if (raw == null) continue;
    final path = raw.split('#').first;
    if (!path.startsWith('http://') && !path.startsWith('https://')) continue;
    final uri = Uri.tryParse(path);
    if (uri != null) urls.add(uri.toString());
  }

  return urls;
}

Set<String> _localImagePaths(String md, String basePath) {
  if (PlatformPaths.isSftpUri(basePath)) return const {};
  final baseDir = Uri.directory(p.dirname(basePath));
  final paths = <String>{};
  for (final m in _mdImage.allMatches(md)) {
    final raw = m.group(1)?.split('#').first;
    if (raw == null || raw.isEmpty) continue;
    final uri = Uri.tryParse(raw);
    if (uri == null) continue;
    final resolved = uri.hasScheme ? uri : baseDir.resolveUri(uri);
    if (resolved.scheme != 'file') continue;
    paths.add(File.fromUri(resolved).path);
  }

  return paths;
}

const _pdfEmbedWidth = 1600;
const _pdfEmbedScale = 2.0;

bool _isNativePdf(String path) =>
    p.extension(path).toLowerCase() == '.pdf' && !wantsGeneratedImage(path);

/// Resolves the markdown text and prefetches any remote images before showing
/// anything. Building [MarkdownBody] only once every image's bytes are in hand
/// keeps inline images (rendered as `WidgetSpan`s) from being measured at a
/// stale zero size and then drawn oversized/clipped when they load late.
class _RenderedMarkdown extends StatefulWidget {
  final String text;
  final String basePath;
  final ValueChanged<String>? onOpenLink;

  const _RenderedMarkdown({
    super.key,
    required this.text,
    required this.basePath,
    this.onOpenLink,
  });

  @override
  State<_RenderedMarkdown> createState() => _RenderedMarkdownState();
}

class _RenderedMarkdownState extends State<_RenderedMarkdown> {
  late final String _md = sanitizeHtml(widget.text);
  final Map<String, Uint8List> _remote = {};
  Map<String, GeneratedOutput> _generated = const {};
  Map<String, String> _pdfPages = const {};
  int _generation = 0;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    final local = _localImagePaths(_md, widget.basePath);
    final generated = local.where(wantsGeneratedImage).toSet();
    if (generated.isNotEmpty) _generate(generated);
    final pdfs = local.where(_isNativePdf).toSet();
    if (pdfs.isNotEmpty) _renderPdfs(pdfs);
    final urls = _remoteImageUrls(_md);
    if (urls.isEmpty) {
      _ready = true;
    } else {
      _prefetch(urls);
    }
  }

  Future<void> _prefetch(Set<String> urls) async {
    await Future.wait(
      urls.map((url) async {
        try {
          final res = await http
              .get(Uri.parse(url))
              .timeout(const Duration(seconds: 10));
          if (res.statusCode == 200) _remote[url] = res.bodyBytes;
        } catch (e, st) {
          log.warn(
            'quick-look',
            'markdown image fetch failed',
            error: e,
            stack: st,
          );
        }
      }),
    );
    if (mounted) setState(() => _ready = true);
  }

  Future<void> _generate(Set<String> paths) async {
    final results = <String, GeneratedOutput>{};
    await Future.wait(
      paths.map((path) async {
        final out = await generateImageFor(File(path));
        if (out != null) results[path] = out;
      }),
    );
    if (!mounted || results.isEmpty) return;
    setState(() {
      _generated = results;
      _generation++;
    });
  }

  Future<void> _renderPdfs(Set<String> paths) async {
    final results = <String, String>{};
    await Future.wait(
      paths.map((path) async {
        final file = File(path);
        if (!await file.exists()) return;
        final out = await PdfThumbnailCache.firstPage(
          FileEntry.fromFileSystemEntity(file),
          width: _pdfEmbedWidth,
        );
        if (out != null) results[path] = out;
      }),
    );
    if (!mounted || results.isEmpty) return;
    setState(() {
      _pdfPages = results;
      _generation++;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const QlCentered.spinner();

    return _MarkdownPreviewBody(
      md: _md,
      basePath: widget.basePath,
      key: ValueKey(_generation),
      remote: _remote,
      generated: _generated,
      pdfPages: _pdfPages,
      onOpenLink: widget.onOpenLink,
    );
  }
}

const _empty = SizedBox.shrink();

class _MarkdownPreviewBody extends StatelessWidget {
  final String md;
  final String basePath;
  final Map<String, Uint8List> remote;
  final Map<String, GeneratedOutput> generated;
  final Map<String, String> pdfPages;
  final ValueChanged<String>? onOpenLink;

  const _MarkdownPreviewBody({
    super.key,
    required this.md,
    required this.basePath,
    required this.remote,
    this.generated = const {},
    this.pdfPages = const {},
    this.onOpenLink,
  });

  void _openLink(String href) {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      final open = onOpenLink;
      final local = open == null ? null : resolveLocalLink(href, basePath);
      if (local != null) open!(local);

      return;
    }
    final cmd = Platform.isWindows
        ? 'explorer'
        : Platform.isMacOS
        ? 'open'
        : 'xdg-open';
    Process.start(cmd, [uri.toString()], mode: ProcessStartMode.detached);
  }

  /// Resolves image sources against the markdown file's own directory and
  /// renders SVG (e.g. shields.io badges) as well as raster images, whether
  /// remote, embedded as data URIs, or on disk. [Uri.resolveUri] handles
  /// `.`/`..`/absolute paths, unlike the package's default builder.
  Widget _buildImage(Uri uri, String? title, String? alt) {
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      final bytes = remote[uri.toString()];
      if (bytes == null) return _empty;

      return _bytesImage(bytes, isSvg: _looksLikeSvg(bytes));
    }
    if (uri.scheme == 'data') {
      final data = uri.data;
      if (data == null || !data.mimeType.startsWith('image/')) return _empty;

      return _bytesImage(
        data.contentAsBytes(),
        isSvg: data.mimeType.contains('svg'),
      );
    }
    if (PlatformPaths.isSftpUri(basePath)) return _empty;
    final baseDir = Uri.directory(p.dirname(basePath));
    final resolved = uri.hasScheme ? uri : baseDir.resolveUri(uri);
    if (resolved.scheme != 'file') return _empty;
    final file = File.fromUri(resolved);
    final ext = p.extension(file.path).toLowerCase().replaceFirst('.', '');
    if (wantsGeneratedImage(file.path)) {
      final out = generated[file.path];

      return out == null ? _empty : generatedImage(out);
    }
    if (ext == 'pdf') {
      final page = pdfPages[file.path];
      if (page == null) return _empty;

      return _fit(
        Image.file(
          File(page),
          scale: _pdfEmbedScale,
          fit: BoxFit.scaleDown,
          errorBuilder: (_, _, _) => _empty,
        ),
      );
    }
    if (ext == 'svg') {
      Uint8List bytes;
      try {
        bytes = file.readAsBytesSync();
      } catch (_) {
        return _empty;
      }

      return _bytesImage(bytes, isSvg: true);
    }

    return _fit(
      Image.file(
        file,
        fit: BoxFit.scaleDown,
        errorBuilder: (_, _, _) => _empty,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final baseFont = context.txt.row.copyWith(height: 1.5, color: AppColors.fg);
    final mutedFont = baseFont.copyWith(color: AppColors.fgMuted);
    final monoFont = context.txt.code.copyWith(color: AppColors.fg);
    final styleSheet = MarkdownStyleSheet(
      p: baseFont,
      h1: context.txt.heading.copyWith(height: 1.3),
      h2: context.txt.dialogTitle.copyWith(height: 1.3),
      h3: context.txt.bodyEmphasis.copyWith(color: AppColors.fgMuted),
      listBullet: baseFont,
      em: baseFont.copyWith(fontStyle: FontStyle.italic),
      strong: baseFont.copyWith(fontWeight: FontWeight.w600),
      code: monoFont.copyWith(backgroundColor: AppColors.bgInput),
      codeblockDecoration: BoxDecoration(color: AppColors.bgInput),
      codeblockPadding: const EdgeInsets.all(10),
      blockSpacing: 10,
      blockquote: mutedFont,
      blockquoteDecoration: BoxDecoration(
        color: AppColors.bgInput,
        border: Border(
          left: BorderSide(color: AppColors.borderColor, width: 3),
        ),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      a: baseFont.copyWith(
        color: AppColors.accent,
        decoration: TextDecoration.underline,
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.bgDivider)),
      ),
    );

    final codeStyle = (styleSheet.code ?? const TextStyle()).copyWith(
      backgroundColor: Colors.transparent,
    );
    final codePadding = styleSheet.codeblockPadding ?? const EdgeInsets.all(10);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: MarkdownBodyView(
        data: md,
        styleSheet: styleSheet,
        onTapLink: _openLink,
        imageBuilder: _buildImage,
        extraBlockSyntaxes: const [GeneratorFenceBlockSyntax()],
        extraBuilders: {
          generatedFenceTag: GeneratedFenceBuilder(
            codeStyle: codeStyle,
            codeDecoration: styleSheet.codeblockDecoration,
            codePadding: codePadding,
          ),
        },
      ),
    );
  }
}

/// Keeps an image within the available width while preserving aspect ratio.
Widget _fit(Widget child) {
  return LayoutBuilder(
    builder: (context, c) {
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: c.maxWidth.isFinite ? c.maxWidth : double.infinity,
        ),
        child: child,
      );
    },
  );
}

Widget _bytesImage(Uint8List bytes, {required bool isSvg}) {
  if (isSvg) {
    final size = _svgIntrinsicSize(bytes);
    final svgBytes = _normalizeSvgForFlutter(bytes);

    return LayoutBuilder(
      builder: (context, c) {
        final maxW = c.maxWidth.isFinite ? c.maxWidth : double.infinity;
        var w = size?.width ?? 240;
        var h = size?.height ?? 160;
        if (w <= 0 || h <= 0) {
          w = 240;
          h = 160;
        }
        if (w > maxW) {
          h = h * (maxW / w);
          w = maxW;
        }
        if (!w.isFinite || !h.isFinite) {
          w = 240;
          h = 160;
        }

        return SizedBox(
          width: w,
          height: h,
          child: ClipRect(
            child: SvgPicture.memory(
              svgBytes,
              width: w,
              height: h,
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
              placeholderBuilder: (_) => _empty,
            ),
          ),
        );
      },
    );
  }

  return _fit(
    Image.memory(
      bytes,
      fit: BoxFit.scaleDown,
      errorBuilder: (_, _, _) => _empty,
    ),
  );
}

bool _looksLikeSvg(Uint8List bytes) {
  final head = String.fromCharCodes(bytes.take(256)).trimLeft().toLowerCase();

  return head.startsWith('<?xml') || head.contains('<svg');
}

Uint8List _normalizeSvgForFlutter(Uint8List bytes) {
  final svg = utf8.decode(bytes, allowMalformed: true);
  final normalized = svg.replaceAllMapped(_textTag, (m) {
    final tag = m[0]!;
    final scale = _scaleTransform.firstMatch(tag);
    if (scale == null) return tag;

    final factor = double.tryParse(scale[2]!);
    if (factor == null || factor <= 0) return tag;

    final fontSize =
        _attrNumber(tag, 'font-size') ?? _inheritedFontSize(svg, m.start);
    var out = tag.replaceFirst(scale[0]!, '');
    out = _scaleAttr(out, 'x', factor);
    out = _scaleAttr(out, 'y', factor);
    out = _scaleAttr(out, 'dx', factor);
    out = _scaleAttr(out, 'dy', factor);
    out = _scaleAttr(out, 'textLength', factor);
    if (fontSize != null) {
      out = _setAttr(out, 'font-size', _formatSvgNumber(fontSize * factor));
    }

    return out;
  });

  return Uint8List.fromList(utf8.encode(normalized));
}

final _svgTag = RegExp(r'<svg[^>]*>', caseSensitive: false);
final _viewBox = RegExp(
  '''viewbox\\s*=\\s*["']([0-9.eE+\\s,-]+)''',
  caseSensitive: false,
);
final _textTag = RegExp(r'<text\b[^>]*>', caseSensitive: false);
final _scaleTransform = RegExp(
  r'''\s*transform\s*=\s*(["'])\s*scale\(\s*([0-9]*\.?[0-9]+)\s*\)\s*\1''',
  caseSensitive: false,
);

double? _attrNumber(String tag, String name) {
  final m = RegExp(
    '$name\\s*=\\s*["\']\\s*([0-9.]+)',
    caseSensitive: false,
  ).firstMatch(tag);

  return m == null ? null : double.tryParse(m[1]!);
}

double? _inheritedFontSize(String svg, int offset) {
  final before = svg.substring(0, offset);
  final matches = RegExp(
    'font-size\\s*=\\s*["\']\\s*([0-9.]+)',
    caseSensitive: false,
  ).allMatches(before);
  if (matches.isEmpty) return null;

  return double.tryParse(matches.last[1]!);
}

String _scaleAttr(String tag, String name, double factor) {
  return tag.replaceAllMapped(
    RegExp('$name\\s*=\\s*(["\'])\\s*([0-9.]+)\\s*\\1', caseSensitive: false),
    (m) =>
        '$name=${m[1]}${_formatSvgNumber(double.parse(m[2]!) * factor)}${m[1]}',
  );
}

String _setAttr(String tag, String name, String value) {
  final attr = RegExp('$name\\s*=\\s*(["\']).*?\\1', caseSensitive: false);
  if (attr.hasMatch(tag)) {
    return tag.replaceFirstMapped(attr, (m) => '$name=${m[1]}$value${m[1]}');
  }

  return tag.replaceFirst('>', ' $name="$value">');
}

String _formatSvgNumber(double value) {
  final fixed = value.toStringAsFixed(6);

  return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Reads an SVG's intrinsic size from the root `<svg>` tag: explicit
/// width/height (units stripped) when present, otherwise the viewBox extent.
Size? _svgIntrinsicSize(Uint8List bytes) {
  final head = String.fromCharCodes(bytes.take(1024));
  final tag = _svgTag.firstMatch(head)?.group(0);
  if (tag == null) return null;

  double? dim(String name) {
    final m = RegExp(
      '$name\\s*=\\s*["\']\\s*([0-9.]+)\\s*([a-z%]*)',
      caseSensitive: false,
    ).firstMatch(tag);
    if (m == null) return null;
    final unit = m.group(2)?.toLowerCase() ?? '';
    if (unit.isNotEmpty && unit != 'px') return null;

    return double.tryParse(m.group(1)!);
  }

  final w = dim('width');
  final h = dim('height');
  if (w != null && h != null) return Size(w, h);

  final vb = _viewBox.firstMatch(tag)?.group(1);
  if (vb != null) {
    final parts = vb
        .trim()
        .split(RegExp(r'[\s,]+'))
        .map(double.tryParse)
        .toList();
    if (parts.length == 4 && parts[2] != null && parts[3] != null) {
      return Size(parts[2]!, parts[3]!);
    }
  }

  return null;
}
