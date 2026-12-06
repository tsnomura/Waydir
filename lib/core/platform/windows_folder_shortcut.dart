import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart'
    show
        COINIT_APARTMENTTHREADED,
        COINIT_DISABLE_OLE1DDE,
        CoInitializeEx,
        CoUninitialize,
        GetFileAttributes,
        IPersistFile,
        IUnknown,
        SetFileAttributes,
        ShellLink,
        STGM_READ,
        WIN32_FIND_DATA;

/// A shell folder shortcut: a read-only folder whose `desktop.ini` hands it
/// to the shell's folder-shortcut handler, so Explorer and every file dialog
/// open whatever its `target.lnk` points at. Unlike a junction it can point
/// at a mapped drive or a UNC path, and unlike a symbolic link it needs no
/// privilege. Placed under [networkShortcutsDir] it is listed under
/// "This PC" in every Open/Save dialog. Only `CLSID2=` is honored;
/// `CLSIDFolder=` is ignored by current Windows builds.
class WindowsFolderShortcut {
  WindowsFolderShortcut._();

  static const _handler = '{0AFACED1-E828-11D1-9187-B532F1E9575D}';
  static const _readOnly = 0x1;
  static const _hidden = 0x2;
  static const _system = 0x4;
  static const _invalidAttributes = 0xFFFFFFFF;
  static const _rawPath = 0x4;
  static const _maxPath = 32768;

  static String? networkShortcutsDir() {
    final appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) return null;

    return p.join(appData, 'Microsoft', 'Windows', 'Network Shortcuts');
  }

  /// Creates [folder] as a folder shortcut if it isn't one yet, and points
  /// it at [target]. Throws when the shortcut can't be written.
  static void write(String folder, String target) {
    Directory(folder).createSync(recursive: true);
    final ini = File(p.join(folder, 'desktop.ini'));
    if (!ini.existsSync()) {
      ini.writeAsStringSync(
        '[.ShellClassInfo]\r\nCLSID2=$_handler\r\nFlags=2\r\n',
      );
      _addAttributes(ini.path, _hidden | _system);
    }
    _addAttributes(folder, _readOnly);
    _withCom(() {
      final link = ShellLink.createInstance();
      final file = IPersistFile.from(link);
      final targetPtr = target.toNativeUtf16();
      final linkPtr = p.join(folder, 'target.lnk').toNativeUtf16();
      try {
        _check(link.setPath(targetPtr), 'set the shortcut target');
        _check(file.save(linkPtr, 1), 'save the shortcut');
      } finally {
        calloc.free(targetPtr);
        calloc.free(linkPtr);
        _release(file);
        _release(link);
      }
    });
  }

  /// Where [folder]'s `target.lnk` points, or null when it has none.
  static String? target(String folder) {
    final lnk = p.join(folder, 'target.lnk');
    if (!File(lnk).existsSync()) return null;

    return _withCom(() {
      final link = ShellLink.createInstance();
      final file = IPersistFile.from(link);
      final linkPtr = lnk.toNativeUtf16();
      final buffer = calloc<Uint16>(_maxPath).cast<Utf16>();
      final data = calloc<WIN32_FIND_DATA>();
      try {
        _check(file.load(linkPtr, STGM_READ), 'load the shortcut');
        _check(
          link.getPath(buffer, _maxPath, data, _rawPath),
          'read the shortcut target',
        );

        return buffer.toDartString();
      } finally {
        calloc.free(linkPtr);
        calloc.free(buffer);
        calloc.free(data);
        _release(file);
        _release(link);
      }
    });
  }

  static T _withCom<T>(T Function() body) {
    final hr = CoInitializeEx(
      nullptr,
      COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE,
    );
    try {
      return body();
    } finally {
      if (hr >= 0) CoUninitialize();
    }
  }

  static void _release(IUnknown object) {
    object
      ..detach()
      ..release();
  }

  static void _addAttributes(String path, int flags) {
    final ptr = path.toNativeUtf16();
    try {
      final current = GetFileAttributes(ptr);
      if (current == _invalidAttributes) return;
      if (current & flags == flags) return;
      SetFileAttributes(ptr, current | flags);
    } finally {
      calloc.free(ptr);
    }
  }

  static void _check(int hr, String what) {
    if (hr < 0) {
      throw FileSystemException(
        'failed to $what (0x${(hr & 0xFFFFFFFF).toRadixString(16)})',
      );
    }
  }
}
