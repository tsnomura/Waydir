import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../i18n/strings.g.dart';
import '../logging/app_logger.dart';

typedef _FreeNative = Void Function(Pointer<Uint8>, IntPtr);
typedef _FreeDart = void Function(Pointer<Uint8>, int);

typedef _AbiNative = Uint32 Function();
typedef _AbiDart = int Function();

typedef _StrNative = Pointer<Utf8> Function();
typedef _StrDart = Pointer<Utf8> Function();

class WaydirCoreException implements Exception {
  final String message;
  const WaydirCoreException(this.message);
  @override
  String toString() => 'WaydirCoreException: $message';
}

class WaydirCoreLoader {
  WaydirCoreLoader._();

  static const int _requiredAbi = 19;

  static DynamicLibrary? _cached;
  static bool _tried = false;
  static String? _resolvedPath;
  static _FreeDart? _freeFn;
  static final Set<String> _warnedNativeOps = {};

  static String? get resolvedPath => _resolvedPath;

  static void warnNative(
    String operation,
    Object error,
    StackTrace stack, {
    bool once = false,
  }) {
    if (once && !_warnedNativeOps.add(operation)) return;
    log.warn(
      'ffi.waydir_core',
      '$operation failed',
      error: error,
      stack: stack,
    );
  }

  static DynamicLibrary? load() {
    if (_tried) return _cached;
    _tried = true;
    final failures = <String>[];
    for (final path in _candidatePaths()) {
      try {
        final lib = DynamicLibrary.open(path);
        final abi = lib.lookupFunction<_AbiNative, _AbiDart>('waydir_core_abi');
        final value = abi();
        if (value < _requiredAbi) {
          failures.add('$path: abi $value < required $_requiredAbi');
          continue;
        }
        _cached = lib;
        _resolvedPath = path;

        return lib;
      } catch (e) {
        failures.add('$path: $e');
      }
    }
    log.error(
      'ffi.waydir_core',
      '${t.errors.nativeCoreNotFound(paths: _candidatePaths().join(', '))}'
          ' | ${failures.join(' | ')}',
    );

    return null;
  }

  static DynamicLibrary requireLib() {
    final lib = load();
    if (lib == null) {
      throw WaydirCoreException(
        t.errors.nativeCoreNotFound(paths: _candidatePaths().join(', ')),
      );
    }

    return lib;
  }

  static void free(Pointer<Uint8> buf, int len) {
    final lib = requireLib();
    final fn = _freeFn ??= lib.lookupFunction<_FreeNative, _FreeDart>(
      'waydir_free',
    );
    fn(buf, len);
  }

  static Uint8List copyAndFree(Pointer<Uint8> buf, int len) {
    final copy = Uint8List.fromList(buf.asTypedList(len));
    free(buf, len);

    return copy;
  }

  static String? buildInfo() {
    final lib = load();
    if (lib == null) return null;
    String sym(String name) {
      try {
        return lib.lookupFunction<_StrNative, _StrDart>(name)().toDartString();
      } catch (e, st) {
        warnNative('read native version symbol $name', e, st, once: true);

        return '?';
      }
    }

    int abi() {
      try {
        return lib.lookupFunction<_AbiNative, _AbiDart>('waydir_core_abi')();
      } catch (e, st) {
        warnNative('read native ABI symbol', e, st, once: true);

        return 0;
      }
    }

    return '${sym('waydir_core_version')} (${sym('waydir_core_git')}) '
        'abi=${abi()}';
  }

  static List<String> _candidatePaths() {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final lib = Platform.isWindows
        ? 'waydir_core.dll'
        : Platform.isMacOS
        ? 'libwaydir_core.dylib'
        : 'libwaydir_core.so';
    final devTarget = p.join(
      Directory.current.path,
      'rust',
      'waydir_core',
      'target',
      'release',
      lib,
    );

    return [
      devTarget,
      p.join(exeDir, 'lib', lib),
      p.join(exeDir, lib),
      if (Platform.isMacOS)
        p.normalize(p.join(exeDir, '..', 'Frameworks', lib)),
      lib,
    ];
  }
}
