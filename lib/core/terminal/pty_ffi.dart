import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../fs/waydir_core_loader.dart';

typedef _PtyOpenNative =
    Uint64 Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Uint16,
      Uint16,
    );
typedef _PtyOpenDart =
    int Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      int,
      int,
    );

typedef _PtyReadNative = Pointer<Uint8> Function(Uint64, Pointer<IntPtr>);
typedef _PtyReadDart = Pointer<Uint8> Function(int, Pointer<IntPtr>);

typedef _PtyWriteNative = Int32 Function(Uint64, Pointer<Uint8>, IntPtr);
typedef _PtyWriteDart = int Function(int, Pointer<Uint8>, int);

typedef _PtyResizeNative = Int32 Function(Uint64, Uint16, Uint16);
typedef _PtyResizeDart = int Function(int, int, int);

typedef _PtyAliveNative = Int32 Function(Uint64);
typedef _PtyAliveDart = int Function(int);

typedef _PtyCloseNative = Void Function(Uint64);
typedef _PtyCloseDart = void Function(int);

class PtyFfi {
  PtyFfi._();

  static _PtyReadDart? _ptyReadFn;
  static _PtyWriteDart? _ptyWriteFn;
  static _PtyAliveDart? _ptyAliveFn;

  static bool supportsPty() {
    final lib = WaydirCoreLoader.load();
    if (lib == null) return false;
    try {
      lib.lookupFunction<_PtyOpenNative, _PtyOpenDart>('waydir_pty_open');

      return true;
    } catch (e, st) {
      WaydirCoreLoader.warnNative('pty support lookup', e, st, once: true);

      return false;
    }
  }

  static int? open({
    required String shell,
    required String cwd,
    required int cols,
    required int rows,
    List<String> args = const [],
    Map<String, String> env = const {},
  }) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_PtyOpenNative, _PtyOpenDart>(
      'waydir_pty_open',
    );
    final shellPtr = shell.toNativeUtf8();
    final cwdPtr = cwd.toNativeUtf8();
    final argsPtr = args.join('\n').toNativeUtf8();
    final envPtr = env.entries
        .map((e) => '${e.key}=${e.value}')
        .join('\n')
        .toNativeUtf8();
    try {
      final id = fn(shellPtr, cwdPtr, argsPtr, envPtr, cols, rows);

      return id == 0 ? null : id;
    } catch (e, st) {
      WaydirCoreLoader.warnNative('pty open', e, st);

      return null;
    } finally {
      calloc.free(shellPtr);
      calloc.free(cwdPtr);
      calloc.free(argsPtr);
      calloc.free(envPtr);
    }
  }

  static Uint8List? read(int id) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = _ptyReadFn ??= lib.lookupFunction<_PtyReadNative, _PtyReadDart>(
      'waydir_pty_read',
    );
    final outLen = calloc<IntPtr>();
    try {
      final buf = fn(id, outLen);
      if (buf == nullptr) return null;

      return WaydirCoreLoader.copyAndFree(buf, outLen.value);
    } catch (e, st) {
      WaydirCoreLoader.warnNative('pty read', e, st);

      return null;
    } finally {
      calloc.free(outLen);
    }
  }

  static void write(int id, Uint8List data) {
    if (data.isEmpty) return;
    final lib = WaydirCoreLoader.requireLib();
    final fn = _ptyWriteFn ??= lib
        .lookupFunction<_PtyWriteNative, _PtyWriteDart>('waydir_pty_write');
    final dataPtr = calloc<Uint8>(data.length);
    try {
      dataPtr.asTypedList(data.length).setRange(0, data.length, data);
      fn(id, dataPtr, data.length);
    } finally {
      calloc.free(dataPtr);
    }
  }

  static void resize(int id, int cols, int rows) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_PtyResizeNative, _PtyResizeDart>(
      'waydir_pty_resize',
    );
    fn(id, cols, rows);
  }

  static bool alive(int id) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = _ptyAliveFn ??= lib
        .lookupFunction<_PtyAliveNative, _PtyAliveDart>('waydir_pty_alive');

    return fn(id) != 0;
  }

  static void close(int id) {
    final lib = WaydirCoreLoader.requireLib();
    final fn = lib.lookupFunction<_PtyCloseNative, _PtyCloseDart>(
      'waydir_pty_close',
    );
    fn(id);
  }
}
