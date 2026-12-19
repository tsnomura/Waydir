import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'waydir_core_loader.dart';

final class SftpStatStruct extends Struct {
  @Int32()
  external int exists;
  @Int32()
  external int isDir;
  @Int64()
  external int size;
  @Int64()
  external int mtimeMs;
}

typedef _SftpOpenNative =
    Pointer<Utf8> Function(
      Pointer<Utf8>,
      Uint16,
      Pointer<Utf8>,
      Uint32,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Uint32>,
      Pointer<Uint64>,
    );
typedef _SftpOpenDart =
    Pointer<Utf8> Function(
      Pointer<Utf8>,
      int,
      Pointer<Utf8>,
      int,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Uint32>,
      Pointer<Uint64>,
    );

typedef _SftpCloseNative = Void Function(Uint64);
typedef _SftpCloseDart = void Function(int);

typedef _SftpRealPathNative = Pointer<Utf8> Function(Uint64, Pointer<Utf8>);
typedef _SftpRealPathDart = Pointer<Utf8> Function(int, Pointer<Utf8>);

typedef _SftpListNative =
    Pointer<Uint8> Function(Uint64, Pointer<Utf8>, Pointer<IntPtr>);
typedef _SftpListDart =
    Pointer<Uint8> Function(int, Pointer<Utf8>, Pointer<IntPtr>);

typedef _SftpStatNative =
    Int32 Function(Uint64, Pointer<Utf8>, Pointer<SftpStatStruct>);
typedef _SftpStatDart =
    int Function(int, Pointer<Utf8>, Pointer<SftpStatStruct>);

typedef _SftpReadNative =
    Pointer<Uint8> Function(Uint64, Pointer<Utf8>, Pointer<IntPtr>);
typedef _SftpReadDart =
    Pointer<Uint8> Function(int, Pointer<Utf8>, Pointer<IntPtr>);

typedef _SftpReadRangeNative =
    Pointer<Uint8> Function(
      Uint64,
      Pointer<Utf8>,
      Int64,
      Int64,
      Pointer<IntPtr>,
    );
typedef _SftpReadRangeDart =
    Pointer<Uint8> Function(int, Pointer<Utf8>, int, int, Pointer<IntPtr>);

typedef _SftpWriteNative =
    Int32 Function(Uint64, Pointer<Utf8>, Pointer<Uint8>, IntPtr);
typedef _SftpWriteDart = int Function(int, Pointer<Utf8>, Pointer<Uint8>, int);

typedef _SftpWriteChunkNative =
    Int32 Function(Uint64, Pointer<Utf8>, Pointer<Uint8>, IntPtr, Int32);
typedef _SftpWriteChunkDart =
    int Function(int, Pointer<Utf8>, Pointer<Uint8>, int, int);

typedef _SftpMkdirNative = Int32 Function(Uint64, Pointer<Utf8>, Int32);
typedef _SftpMkdirDart = int Function(int, Pointer<Utf8>, int);

typedef _SftpRemoveNative = Int32 Function(Uint64, Pointer<Utf8>, Int32);
typedef _SftpRemoveDart = int Function(int, Pointer<Utf8>, int);

typedef _SftpRenameNative =
    Int32 Function(Uint64, Pointer<Utf8>, Pointer<Utf8>);
typedef _SftpRenameDart = int Function(int, Pointer<Utf8>, Pointer<Utf8>);

typedef _SftpFreeStrNative = Void Function(Pointer<Utf8>);
typedef _SftpFreeStrDart = void Function(Pointer<Utf8>);

typedef _SftpOpenWriterNative =
    Int32 Function(Uint64, Pointer<Utf8>, Int32, Pointer<Uint64>);
typedef _SftpOpenWriterDart =
    int Function(int, Pointer<Utf8>, int, Pointer<Uint64>);

typedef _SftpWriterWriteNative = Int32 Function(Uint64, Pointer<Uint8>, IntPtr);
typedef _SftpWriterWriteDart = int Function(int, Pointer<Uint8>, int);

typedef _SftpWriterCloseNative = Int32 Function(Uint64);
typedef _SftpWriterCloseDart = int Function(int);

typedef _SftpOpenReaderNative =
    Int32 Function(Uint64, Pointer<Utf8>, Pointer<Uint64>, Pointer<Int64>);
typedef _SftpOpenReaderDart =
    int Function(int, Pointer<Utf8>, Pointer<Uint64>, Pointer<Int64>);

typedef _SftpReaderReadNative =
    Pointer<Uint8> Function(Uint64, IntPtr, Pointer<IntPtr>);
typedef _SftpReaderReadDart =
    Pointer<Uint8> Function(int, int, Pointer<IntPtr>);

typedef _SftpReaderCloseNative = Int32 Function(Uint64);
typedef _SftpReaderCloseDart = int Function(int);

class SftpOpenResult {
  final int status;
  final int sessionId;
  final String? errorMessage;

  const SftpOpenResult({
    required this.status,
    required this.sessionId,
    this.errorMessage,
  });

  bool get isOk => status == 0;
  bool get isAuthRequired => status == 1;
  bool get isError => status == 2;
}

class SftpFfi {
  SftpFfi._();

  static SftpOpenResult open({
    required String host,
    required int port,
    required String user,
    required int authKind,
    String? password,
    String? keyPath,
    String? passphrase,
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpOpenNative, _SftpOpenDart>(
      'waydir_sftp_session_open',
    );
    final freeStr = lib.lookupFunction<_SftpFreeStrNative, _SftpFreeStrDart>(
      'waydir_sftp_free_cstr',
    );
    final hostP = host.toNativeUtf8();
    final userP = user.toNativeUtf8();
    final passP = (password ?? '').isEmpty
        ? nullptr.cast<Utf8>()
        : password!.toNativeUtf8();
    final keyP = (keyPath ?? '').isEmpty
        ? nullptr.cast<Utf8>()
        : keyPath!.toNativeUtf8();
    final phP = (passphrase ?? '').isEmpty
        ? nullptr.cast<Utf8>()
        : passphrase!.toNativeUtf8();
    final outStatus = calloc<Uint32>();
    final outSession = calloc<Uint64>();
    try {
      final errPtr = fn(
        hostP,
        port,
        userP,
        authKind,
        passP,
        keyP,
        phP,
        outStatus,
        outSession,
      );
      String? errMsg;
      if (errPtr != nullptr) {
        errMsg = errPtr.toDartString();
        freeStr(errPtr);
      }

      return SftpOpenResult(
        status: outStatus.value,
        sessionId: outSession.value,
        errorMessage: errMsg,
      );
    } finally {
      calloc.free(hostP);
      calloc.free(userP);
      if (passP != nullptr) calloc.free(passP);
      if (keyP != nullptr) calloc.free(keyP);
      if (phP != nullptr) calloc.free(phP);
      calloc.free(outStatus);
      calloc.free(outSession);
    }
  }

  static void close(int sessionId) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpCloseNative, _SftpCloseDart>(
      'waydir_sftp_session_close',
    );
    fn(sessionId);
  }

  static String? realPath(int sessionId, String path) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpRealPathDart fn;
    final _SftpFreeStrDart freeStr;
    try {
      fn = lib.lookupFunction<_SftpRealPathNative, _SftpRealPathDart>(
        'waydir_sftp_realpath',
      );
      freeStr = lib.lookupFunction<_SftpFreeStrNative, _SftpFreeStrDart>(
        'waydir_sftp_free_cstr',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp realpath symbol lookup',
        e,
        st,
        once: true,
      );

      return null;
    }
    final pathP = path.toNativeUtf8();
    try {
      final ptr = fn(sessionId, pathP);
      if (ptr == nullptr) return null;
      final out = ptr.toDartString();
      freeStr(ptr);

      return out;
    } finally {
      calloc.free(pathP);
    }
  }

  static Uint8List? list(int sessionId, String path) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpListNative, _SftpListDart>(
      'waydir_sftp_list',
    );
    final pathP = path.toNativeUtf8();
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(sessionId, pathP, outLen);
      if (buf == nullptr) return null;

      return WaydirCoreLoader.copyAndFree(buf, outLen.value);
    } finally {
      calloc.free(pathP);
      calloc.free(outLen);
    }
  }

  static ({bool exists, bool isDir, int size, int mtimeMs})? stat(
    int sessionId,
    String path,
  ) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpStatNative, _SftpStatDart>(
      'waydir_sftp_stat',
    );
    final pathP = path.toNativeUtf8();
    final outStat = calloc<SftpStatStruct>();
    try {
      final rc = fn(sessionId, pathP, outStat);
      if (rc != 0) return null;

      return (
        exists: outStat.ref.exists != 0,
        isDir: outStat.ref.isDir != 0,
        size: outStat.ref.size,
        mtimeMs: outStat.ref.mtimeMs,
      );
    } finally {
      calloc.free(pathP);
      calloc.free(outStat);
    }
  }

  static Uint8List? read(
    int sessionId,
    String path, {
    int start = -1,
    int length = -1,
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final rangeRequested = start >= 0 || length >= 0;
    _SftpReadRangeDart? rangeFn;
    if (rangeRequested) {
      try {
        rangeFn = lib.lookupFunction<_SftpReadRangeNative, _SftpReadRangeDart>(
          'waydir_sftp_read_range',
        );
      } catch (e, st) {
        WaydirCoreLoader.warnNative(
          'sftp read range symbol lookup',
          e,
          st,
          once: true,
        );
      }
    }
    final fn = rangeFn == null
        ? lib.lookupFunction<_SftpReadNative, _SftpReadDart>('waydir_sftp_read')
        : null;
    final pathP = path.toNativeUtf8();
    final outLen = calloc<IntPtr>();
    try {
      final buf = rangeFn == null
          ? fn!(sessionId, pathP, outLen)
          : rangeFn(sessionId, pathP, start, length, outLen);
      if (buf == nullptr) return null;
      var copy = WaydirCoreLoader.copyAndFree(buf, outLen.value);
      if (rangeRequested && rangeFn == null) {
        final s = start > 0 ? start : 0;
        if (s >= copy.length) return Uint8List(0);
        final end = length > 0
            ? s + length > copy.length
                  ? copy.length
                  : s + length
            : copy.length;
        copy = Uint8List.sublistView(copy, s, end);
      }

      return copy;
    } finally {
      calloc.free(pathP);
      calloc.free(outLen);
    }
  }

  static bool write(int sessionId, String path, Uint8List data) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpWriteNative, _SftpWriteDart>(
      'waydir_sftp_write',
    );
    final pathP = path.toNativeUtf8();
    final dataPtr = calloc<Uint8>(data.length);
    try {
      if (data.isNotEmpty) {
        dataPtr.asTypedList(data.length).setRange(0, data.length, data);
      }

      return fn(sessionId, pathP, dataPtr, data.length) == 0;
    } finally {
      calloc.free(pathP);
      calloc.free(dataPtr);
    }
  }

  static bool supportsWriteChunk() {
    final lib = WaydirCoreLoader.requireLib();
    try {
      lib.lookupFunction<_SftpWriteChunkNative, _SftpWriteChunkDart>(
        'waydir_sftp_write_chunk',
      );

      return true;
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp write chunk support lookup',
        e,
        st,
        once: true,
      );

      return false;
    }
  }

  static bool writeChunk(
    int sessionId,
    String path,
    Uint8List data, {
    required bool append,
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpWriteChunkDart fn;
    try {
      fn = lib.lookupFunction<_SftpWriteChunkNative, _SftpWriteChunkDart>(
        'waydir_sftp_write_chunk',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp write chunk symbol lookup',
        e,
        st,
        once: true,
      );

      return false;
    }
    final pathP = path.toNativeUtf8();
    final dataPtr = calloc<Uint8>(data.length);
    try {
      if (data.isNotEmpty) {
        dataPtr.asTypedList(data.length).setRange(0, data.length, data);
      }

      return fn(sessionId, pathP, dataPtr, data.length, append ? 1 : 0) == 0;
    } finally {
      calloc.free(pathP);
      calloc.free(dataPtr);
    }
  }

  static bool supportsStreaming() {
    final lib = WaydirCoreLoader.requireLib();
    try {
      lib.lookupFunction<_SftpOpenWriterNative, _SftpOpenWriterDart>(
        'waydir_sftp_open_writer',
      );
      lib.lookupFunction<_SftpReaderReadNative, _SftpReaderReadDart>(
        'waydir_sftp_reader_read',
      );

      return true;
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp streaming support lookup',
        e,
        st,
        once: true,
      );

      return false;
    }
  }

  static int? openWriter(int sessionId, String path, {bool append = false}) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpOpenWriterDart fn;
    try {
      fn = lib.lookupFunction<_SftpOpenWriterNative, _SftpOpenWriterDart>(
        'waydir_sftp_open_writer',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp open writer symbol lookup',
        e,
        st,
        once: true,
      );

      return null;
    }
    final pathP = path.toNativeUtf8();
    final outId = calloc<Uint64>();
    try {
      final rc = fn(sessionId, pathP, append ? 1 : 0, outId);
      if (rc != 0) return null;

      return outId.value;
    } finally {
      calloc.free(pathP);
      calloc.free(outId);
    }
  }

  static bool writerWrite(int writerId, Uint8List data) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpWriterWriteDart fn;
    try {
      fn = lib.lookupFunction<_SftpWriterWriteNative, _SftpWriterWriteDart>(
        'waydir_sftp_writer_write',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp writer write symbol lookup',
        e,
        st,
        once: true,
      );

      return false;
    }
    if (data.isEmpty) {
      return fn(writerId, nullptr, 0) == 0;
    }
    final dataPtr = calloc<Uint8>(data.length);
    try {
      dataPtr.asTypedList(data.length).setRange(0, data.length, data);

      return fn(writerId, dataPtr, data.length) == 0;
    } finally {
      calloc.free(dataPtr);
    }
  }

  static bool writerClose(int writerId) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpWriterCloseDart fn;
    try {
      fn = lib.lookupFunction<_SftpWriterCloseNative, _SftpWriterCloseDart>(
        'waydir_sftp_writer_close',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp writer close symbol lookup',
        e,
        st,
        once: true,
      );

      return false;
    }

    return fn(writerId) == 0;
  }

  static ({int readerId, int size})? openReader(int sessionId, String path) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpOpenReaderDart fn;
    try {
      fn = lib.lookupFunction<_SftpOpenReaderNative, _SftpOpenReaderDart>(
        'waydir_sftp_open_reader',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp open reader symbol lookup',
        e,
        st,
        once: true,
      );

      return null;
    }
    final pathP = path.toNativeUtf8();
    final outId = calloc<Uint64>();
    final outSize = calloc<Int64>();
    try {
      final rc = fn(sessionId, pathP, outId, outSize);
      if (rc != 0) return null;

      return (readerId: outId.value, size: outSize.value);
    } finally {
      calloc.free(pathP);
      calloc.free(outId);
      calloc.free(outSize);
    }
  }

  static Uint8List? readerRead(int readerId, int maxLen) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpReaderReadDart fn;
    try {
      fn = lib.lookupFunction<_SftpReaderReadNative, _SftpReaderReadDart>(
        'waydir_sftp_reader_read',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp reader read symbol lookup',
        e,
        st,
        once: true,
      );

      return null;
    }
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(readerId, maxLen, outLen);
      if (buf == nullptr) return null;

      return WaydirCoreLoader.copyAndFree(buf, outLen.value);
    } finally {
      calloc.free(outLen);
    }
  }

  static bool readerClose(int readerId) {
    final lib = WaydirCoreLoader.requireLib();
    final _SftpReaderCloseDart fn;
    try {
      fn = lib.lookupFunction<_SftpReaderCloseNative, _SftpReaderCloseDart>(
        'waydir_sftp_reader_close',
      );
    } catch (e, st) {
      WaydirCoreLoader.warnNative(
        'sftp reader close symbol lookup',
        e,
        st,
        once: true,
      );

      return false;
    }

    return fn(readerId) == 0;
  }

  static bool mkdir(int sessionId, String path, {bool recursive = false}) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpMkdirNative, _SftpMkdirDart>(
      'waydir_sftp_mkdir',
    );
    final pathP = path.toNativeUtf8();
    try {
      return fn(sessionId, pathP, recursive ? 1 : 0) == 0;
    } finally {
      calloc.free(pathP);
    }
  }

  static bool remove(int sessionId, String path, {bool recursive = false}) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpRemoveNative, _SftpRemoveDart>(
      'waydir_sftp_remove',
    );
    final pathP = path.toNativeUtf8();
    try {
      return fn(sessionId, pathP, recursive ? 1 : 0) == 0;
    } finally {
      calloc.free(pathP);
    }
  }

  static bool rename(int sessionId, String from, String to) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_SftpRenameNative, _SftpRenameDart>(
      'waydir_sftp_rename',
    );
    final fromP = from.toNativeUtf8();
    final toP = to.toNativeUtf8();
    try {
      return fn(sessionId, fromP, toP) == 0;
    } finally {
      calloc.free(fromP);
      calloc.free(toP);
    }
  }
}
