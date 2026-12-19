import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'waydir_core_loader.dart';

typedef _SearchNative =
    Pointer<Uint8> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Bool,
      Uint8,
      Bool,
      Uint32,
      Pointer<IntPtr>,
    );
typedef _SearchDart =
    Pointer<Uint8> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      bool,
      int,
      bool,
      int,
      Pointer<IntPtr>,
    );

typedef _SearchStartNative =
    Pointer<Void> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Bool,
      Uint8,
      Bool,
      Uint32,
    );
typedef _SearchStartDart =
    Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, bool, int, bool, int);

typedef _SearchPollNative =
    Pointer<Uint8> Function(
      Pointer<Void>,
      Pointer<IntPtr>,
      Pointer<IntPtr>,
      Pointer<Int32>,
    );
typedef _SearchPollDart =
    Pointer<Uint8> Function(
      Pointer<Void>,
      Pointer<IntPtr>,
      Pointer<IntPtr>,
      Pointer<Int32>,
    );

typedef _SessionVoidNative = Void Function(Pointer<Void>);
typedef _SessionVoidDart = void Function(Pointer<Void>);

typedef _FolderScanStartNative = Pointer<Void> Function(Pointer<Utf8>);
typedef _FolderScanStartDart = Pointer<Void> Function(Pointer<Utf8>);

typedef _FolderScanPollNative =
    Void Function(
      Pointer<Void>,
      Pointer<Uint64>,
      Pointer<IntPtr>,
      Pointer<Int32>,
    );
typedef _FolderScanPollDart =
    void Function(
      Pointer<Void>,
      Pointer<Uint64>,
      Pointer<IntPtr>,
      Pointer<Int32>,
    );

typedef _ListNative =
    Pointer<Uint8> Function(Pointer<Utf8>, Bool, Pointer<IntPtr>);
typedef _ListDart =
    Pointer<Uint8> Function(Pointer<Utf8>, bool, Pointer<IntPtr>);

typedef _EnumNative =
    Pointer<Uint8> Function(Pointer<Utf8>, Bool, Bool, Pointer<IntPtr>);
typedef _EnumDart =
    Pointer<Uint8> Function(Pointer<Utf8>, bool, bool, Pointer<IntPtr>);

typedef _FilesEqualNative = Int32 Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _FilesEqualDart = int Function(Pointer<Utf8>, Pointer<Utf8>);

class SearchPollResult {
  final Uint8List? batch;
  final int scanned;
  final bool done;
  const SearchPollResult(this.batch, this.scanned, this.done);
}

class FolderScanPollResult {
  final int bytes;
  final int items;
  final bool done;
  const FolderScanPollResult(this.bytes, this.items, this.done);
}

class FsFfi {
  FsFfi._();

  static Uint8List? search(
    String root,
    String query,
    bool includeHidden, {
    int mode = 0,
    bool content = false,
    int maxDepth = 0,
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SearchNative, _SearchDart>('waydir_search');
    final rootPtr = root.toNativeUtf8();
    final queryPtr = query.toNativeUtf8();
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(
        rootPtr,
        queryPtr,
        includeHidden,
        mode,
        content,
        maxDepth,
        outLen,
      );
      if (buf == nullptr) return null;

      return WaydirCoreLoader.copyAndFree(buf, outLen.value);
    } catch (e, st) {
      WaydirCoreLoader.warnNative('search', e, st);

      return null;
    } finally {
      calloc.free(rootPtr);
      calloc.free(queryPtr);
      calloc.free(outLen);
    }
  }

  static int? searchStart(
    String root,
    String query,
    bool includeHidden, {
    int mode = 0,
    bool content = false,
    int maxDepth = 0,
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final start = lib.lookupFunction<_SearchStartNative, _SearchStartDart>(
      'waydir_search_start',
    );
    final rootPtr = root.toNativeUtf8();
    final queryPtr = query.toNativeUtf8();
    try {
      final session = start(
        rootPtr,
        queryPtr,
        includeHidden,
        mode,
        content,
        maxDepth,
      );
      if (session == nullptr) return null;

      return session.address;
    } catch (e, st) {
      WaydirCoreLoader.warnNative('search start', e, st);

      return null;
    } finally {
      calloc.free(rootPtr);
      calloc.free(queryPtr);
    }
  }

  static SearchPollResult searchPoll(int session) {
    final lib = WaydirCoreLoader.requireLib();
    final poll = lib.lookupFunction<_SearchPollNative, _SearchPollDart>(
      'waydir_search_poll',
    );
    final sessionPtr = Pointer<Void>.fromAddress(session);
    final outLen = calloc<IntPtr>();
    final outScanned = calloc<IntPtr>();
    final outDone = calloc<Int32>();
    try {
      final buf = poll(sessionPtr, outLen, outScanned, outDone);
      final scanned = outScanned.value;
      final done = outDone.value != 0;
      if (buf == nullptr) {
        return SearchPollResult(null, scanned, done);
      }

      return SearchPollResult(
        WaydirCoreLoader.copyAndFree(buf, outLen.value),
        scanned,
        done,
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative('search poll', e, st);

      return const SearchPollResult(null, 0, true);
    } finally {
      calloc.free(outLen);
      calloc.free(outScanned);
      calloc.free(outDone);
    }
  }

  static void searchCancel(int session) {
    final lib = WaydirCoreLoader.requireLib();
    final cancel = lib.lookupFunction<_SessionVoidNative, _SessionVoidDart>(
      'waydir_search_cancel',
    );
    cancel(Pointer<Void>.fromAddress(session));
  }

  static void searchFree(int session) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SessionVoidNative, _SessionVoidDart>(
      'waydir_search_free',
    );
    fn(Pointer<Void>.fromAddress(session));
  }

  static int? folderScanStart(String root) {
    final lib = WaydirCoreLoader.requireLib();
    final start = lib
        .lookupFunction<_FolderScanStartNative, _FolderScanStartDart>(
          'waydir_folder_scan_start',
        );
    final rootPtr = root.toNativeUtf8();
    try {
      final session = start(rootPtr);
      if (session == nullptr) return null;

      return session.address;
    } catch (e, st) {
      WaydirCoreLoader.warnNative('folder scan start', e, st);

      return null;
    } finally {
      calloc.free(rootPtr);
    }
  }

  static FolderScanPollResult folderScanPoll(int session) {
    final lib = WaydirCoreLoader.requireLib();
    final poll = lib.lookupFunction<_FolderScanPollNative, _FolderScanPollDart>(
      'waydir_folder_scan_poll',
    );
    final sessionPtr = Pointer<Void>.fromAddress(session);
    final outBytes = calloc<Uint64>();
    final outItems = calloc<IntPtr>();
    final outDone = calloc<Int32>();
    try {
      poll(sessionPtr, outBytes, outItems, outDone);

      return FolderScanPollResult(
        outBytes.value,
        outItems.value,
        outDone.value != 0,
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative('folder scan poll', e, st);

      return const FolderScanPollResult(0, 0, true);
    } finally {
      calloc.free(outBytes);
      calloc.free(outItems);
      calloc.free(outDone);
    }
  }

  static void folderScanCancel(int session) {
    final lib = WaydirCoreLoader.requireLib();
    final cancel = lib.lookupFunction<_SessionVoidNative, _SessionVoidDart>(
      'waydir_folder_scan_cancel',
    );
    cancel(Pointer<Void>.fromAddress(session));
  }

  static void folderScanFree(int session) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SessionVoidNative, _SessionVoidDart>(
      'waydir_folder_scan_free',
    );
    fn(Pointer<Void>.fromAddress(session));
  }

  static Uint8List? listDir(String path, {bool withStat = true}) {
    final lib = WaydirCoreLoader.requireLib();
    final list = lib.lookupFunction<_ListNative, _ListDart>('waydir_list');
    final pathPtr = path.toNativeUtf8();
    final outLen = calloc<IntPtr>();
    try {
      final buf = list(pathPtr, withStat, outLen);
      if (buf == nullptr) return null;

      return WaydirCoreLoader.copyAndFree(buf, outLen.value);
    } catch (e, st) {
      WaydirCoreLoader.warnNative('list dir', e, st);

      return null;
    } finally {
      calloc.free(pathPtr);
      calloc.free(outLen);
    }
  }

  static Uint8List? enumerate(
    String root, {
    bool postorder = true,
    bool withStat = false,
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_EnumNative, _EnumDart>('waydir_enumerate');
    final rootPtr = root.toNativeUtf8();
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(rootPtr, postorder, withStat, outLen);
      if (buf == nullptr) return null;

      return WaydirCoreLoader.copyAndFree(buf, outLen.value);
    } catch (e, st) {
      WaydirCoreLoader.warnNative('enumerate', e, st);

      return null;
    } finally {
      calloc.free(rootPtr);
      calloc.free(outLen);
    }
  }

  static List<bool?> filesEqual(List<(String, String)> pairs) {
    if (pairs.isEmpty) return const [];
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_FilesEqualNative, _FilesEqualDart>(
      'waydir_files_equal',
    );
    final out = <bool?>[];
    for (final pair in pairs) {
      final left = pair.$1.toNativeUtf8();
      final right = pair.$2.toNativeUtf8();
      try {
        final r = fn(left, right);
        out.add(r < 0 ? null : r == 1);
      } catch (e, st) {
        WaydirCoreLoader.warnNative('files equal', e, st, once: true);
        out.add(null);
      } finally {
        calloc.free(left);
        calloc.free(right);
      }
    }

    return out;
  }
}
