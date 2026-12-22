import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

final class _IconId extends Struct {
  @Uint32()
  external int size;
  @IntPtr()
  external int window;
  @Uint32()
  external int id;
  external win.GUID guid;
}

final _iconRect = using((arena) {
  final path = arena<Uint16>(32768).cast<Utf16>();
  final length = win.GetSystemDirectory(path, 32768);
  if (length == 0 || length >= 32768) throw const OSError('无法定位 Shell32');
  return DynamicLibrary.open(
    '${path.toDartString()}\\shell32.dll',
  ).lookupFunction<
    Int32 Function(Pointer<_IconId>, Pointer<win.RECT>),
    int Function(Pointer<_IconId>, Pointer<win.RECT>)
  >('Shell_NotifyIconGetRect');
});

// tray_manager 0.5.3 uses uID 1 and ignores NIM_ADD's return value.
// Windows also returns success for an icon in the overflow menu.
bool hasWindowsTrayIcon(int window) => using((arena) {
  final icon = arena<_IconId>();
  icon.ref
    ..size = sizeOf<_IconId>()
    ..window = window
    ..id = 1;
  return win.SUCCEEDED(_iconRect(icon, arena<win.RECT>()));
});
