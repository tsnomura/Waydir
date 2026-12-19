import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../fs/waydir_core_loader.dart';

typedef _PdfSizesNative =
    Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<IntPtr>);
typedef _PdfSizesDart =
    Pointer<Uint8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<IntPtr>);

typedef _PdfRenderNative =
    Pointer<Uint8> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Int32,
      Int32,
      Pointer<Int32>,
      Pointer<Int32>,
      Pointer<IntPtr>,
    );
typedef _PdfRenderDart =
    Pointer<Uint8> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      int,
      int,
      Pointer<Int32>,
      Pointer<Int32>,
      Pointer<IntPtr>,
    );

class PdfRenderedPage {
  final int width;
  final int height;
  final Uint8List rgba;
  const PdfRenderedPage(this.width, this.height, this.rgba);
}

class PdfFfi {
  PdfFfi._();

  static String _pdfiumPath() {
    final core = WaydirCoreLoader.resolvedPath;
    if (core == null || !core.contains(Platform.pathSeparator)) return '';
    final name = Platform.isWindows
        ? 'pdfium.dll'
        : Platform.isMacOS
        ? 'libpdfium.dylib'
        : 'libpdfium.so';

    return p.join(p.dirname(core), name);
  }

  static List<double>? pageAspects(String pdfPath) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_PdfSizesNative, _PdfSizesDart>(
      'waydir_pdf_page_sizes',
    );
    final libPtr = _pdfiumPath().toNativeUtf8();
    final pathPtr = pdfPath.toNativeUtf8();
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(libPtr, pathPtr, outLen);
      if (buf == nullptr) return null;
      final bytes = WaydirCoreLoader.copyAndFree(buf, outLen.value);
      final data = ByteData.sublistView(bytes);
      final count = data.getUint32(0, Endian.big);
      final aspects = <double>[];
      var off = 4;
      for (var i = 0; i < count && off + 8 <= bytes.length; i++) {
        final w = data.getFloat32(off, Endian.big);
        final h = data.getFloat32(off + 4, Endian.big);
        off += 8;
        aspects.add(w > 0 && h > 0 ? h / w : 1.414);
      }

      return aspects;
    } catch (e, st) {
      WaydirCoreLoader.warnNative('PDF page aspects', e, st);

      return null;
    } finally {
      calloc.free(libPtr);
      calloc.free(pathPtr);
      calloc.free(outLen);
    }
  }

  static PdfRenderedPage? renderPage(
    String pdfPath,
    int pageIndex,
    int targetWidth,
  ) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_PdfRenderNative, _PdfRenderDart>(
      'waydir_pdf_render',
    );
    final libPtr = _pdfiumPath().toNativeUtf8();
    final pathPtr = pdfPath.toNativeUtf8();
    final outW = calloc<Int32>();
    final outH = calloc<Int32>();
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(
        libPtr,
        pathPtr,
        pageIndex,
        targetWidth,
        outW,
        outH,
        outLen,
      );
      if (buf == nullptr) return null;
      final copy = WaydirCoreLoader.copyAndFree(buf, outLen.value);

      return PdfRenderedPage(outW.value, outH.value, copy);
    } catch (e, st) {
      WaydirCoreLoader.warnNative('PDF page render', e, st);

      return null;
    } finally {
      calloc.free(libPtr);
      calloc.free(pathPtr);
      calloc.free(outW);
      calloc.free(outH);
      calloc.free(outLen);
    }
  }
}
