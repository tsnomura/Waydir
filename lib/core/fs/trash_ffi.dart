import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../i18n/strings.g.dart';
import '../logging/app_logger.dart';
import 'waydir_core_loader.dart';

typedef _TrashNative =
    Pointer<Uint8> Function(Pointer<Pointer<Utf8>>, IntPtr, Pointer<IntPtr>);
typedef _TrashDart =
    Pointer<Uint8> Function(Pointer<Pointer<Utf8>>, int, Pointer<IntPtr>);

typedef _TrashListNative = Pointer<Uint8> Function(Pointer<IntPtr>);
typedef _TrashListDart = Pointer<Uint8> Function(Pointer<IntPtr>);

class WaydirTrashFailure {
  final String path;
  final String message;

  const WaydirTrashFailure(this.path, this.message);
}

class NativeTrashItem {
  final String id;
  final String name;
  final String originalPath;
  final DateTime deletedAt;
  final int size;
  final bool isDirectory;

  const NativeTrashItem({
    required this.id,
    required this.name,
    required this.originalPath,
    required this.deletedAt,
    required this.size,
    required this.isDirectory,
  });
}

class TrashFfi {
  TrashFfi._();

  static List<WaydirTrashFailure> trash(List<String> paths) =>
      _trashBySymbol('waydir_trash', paths);

  static List<WaydirTrashFailure> restore(List<String> ids) =>
      _trashBySymbol('waydir_trash_restore', ids);

  static List<WaydirTrashFailure> purge(List<String> ids) =>
      _trashBySymbol('waydir_trash_purge', ids);

  static List<NativeTrashItem> list() {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_TrashListNative, _TrashListDart>(
      'waydir_trash_list',
    );
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(outLen);
      if (buf == nullptr) return const [];
      final bytes = WaydirCoreLoader.copyAndFree(buf, outLen.value);
      final items = _decodeNativeTrashItems(bytes);
      log.warn(
        'ffi.trash',
        'native trash list returned ${items.length} entries; ${WaydirCoreLoader.buildInfo()}',
      );

      return items;
    } finally {
      calloc.free(outLen);
    }
  }

  static List<WaydirTrashFailure> _trashBySymbol(
    String symbol,
    List<String> args,
  ) {
    if (args.isEmpty) return const [];
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_TrashNative, _TrashDart>(symbol);
    final ptrs = calloc<Pointer<Utf8>>(args.length);
    final allocated = <Pointer<Utf8>>[];
    final outLen = calloc<IntPtr>();
    try {
      for (var i = 0; i < args.length; i++) {
        final ptr = args[i].toNativeUtf8();
        allocated.add(ptr);
        ptrs[i] = ptr;
      }
      final buf = fn(ptrs, args.length, outLen);
      if (buf == nullptr) return const [];
      final bytes = WaydirCoreLoader.copyAndFree(buf, outLen.value);

      return _decodeTrashFailures(bytes);
    } finally {
      for (final ptr in allocated) {
        calloc.free(ptr);
      }
      calloc.free(ptrs);
      calloc.free(outLen);
    }
  }

  static List<WaydirTrashFailure> _decodeTrashFailures(Uint8List bytes) {
    final failures = <WaydirTrashFailure>[];
    final data = ByteData.sublistView(bytes);
    var off = 0;
    while (off + 8 <= bytes.length) {
      final pathLen = data.getUint32(off);
      final msgLen = data.getUint32(off + 4);
      off += 8;
      if (off + pathLen + msgLen > bytes.length) break;
      final path = utf8.decode(bytes.sublist(off, off + pathLen));
      off += pathLen;
      final msg = utf8.decode(bytes.sublist(off, off + msgLen));
      off += msgLen;
      failures.add(WaydirTrashFailure(path, msg));
    }

    return failures;
  }

  static List<NativeTrashItem> _decodeNativeTrashItems(Uint8List bytes) {
    final items = <NativeTrashItem>[];
    final data = ByteData.sublistView(bytes);
    var off = 0;
    if (bytes.length < 4) return const [];
    final count = data.getUint32(off);
    off += 4;

    String? readString() {
      if (off + 4 > bytes.length) return null;
      final len = data.getUint32(off);
      off += 4;
      if (off + len > bytes.length) return null;
      final value = utf8.decode(bytes.sublist(off, off + len));
      off += len;

      return value;
    }

    if (count == 0xFFFFFFFF) {
      final message = readString() ?? t.errors.nativeTrashListFailed;
      log.error('ffi.trash', message);
      throw WaydirCoreException(
        t.errors.nativeTrashListFailedWithMessage(message: message),
      );
    }

    for (var i = 0; i < count; i++) {
      final id = readString();
      final name = readString();
      final originalPath = readString();
      if (id == null || name == null || originalPath == null) break;
      if (off + 17 > bytes.length) break;
      final deletedAtMs = data.getUint64(off);
      off += 8;
      final size = data.getUint64(off);
      off += 8;
      final isDirectory = bytes[off] != 0;
      off += 1;
      items.add(
        NativeTrashItem(
          id: id,
          name: name,
          originalPath: originalPath,
          deletedAt: DateTime.fromMillisecondsSinceEpoch(
            deletedAtMs,
            isUtc: true,
          ).toLocal(),
          size: size,
          isDirectory: isDirectory,
        ),
      );
    }

    return items;
  }
}
