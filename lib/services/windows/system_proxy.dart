import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:win32/win32.dart'
    show HKEY_CURRENT_USER, REG_DWORD, REG_SZ, RegSetKeyValue;

const _internetSettings =
    r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';

// No await between writing ProxyServer and ProxyEnable. A later disable must
// never be overtaken by an earlier enable, even when WinINet is slow.
Future<void> setWindowsProxy(
  bool enabled,
  String server, {
  required bool fast,
}) async {
  using((arena) {
    final path = _internetSettings.toNativeUtf16(allocator: arena);
    void write(String name, int type, Pointer data, int bytes) {
      final status = RegSetKeyValue(
        HKEY_CURRENT_USER.toSigned(32),
        path,
        name.toNativeUtf16(allocator: arena),
        type,
        data,
        bytes,
      );
      if (status != 0) throw OSError('写入系统代理 $name 失败', status);
    }

    if (enabled) {
      final address = server.toNativeUtf16(allocator: arena);
      write(
        'ProxyServer',
        REG_SZ,
        address,
        (server.length + 1) * sizeOf<Uint16>(),
      );
    }
    final flag = arena<Uint32>()..value = enabled ? 1 : 0;
    write('ProxyEnable', REG_DWORD, flag, sizeOf<Uint32>());
  });

  final refresh = Isolate.run(_notifyWinInet).catchError((Object error) {
    debugPrint('刷新系统代理失败：$error');
  });
  if (fast) {
    await refresh.timeout(const Duration(milliseconds: 150), onTimeout: () {});
  } else {
    unawaited(refresh);
  }
}

void _notifyWinInet() {
  final library = DynamicLibrary.open('wininet.dll');
  try {
    final notify = library
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32),
          int Function(int, int, Pointer<Void>, int)
        >('InternetSetOptionW');
    const settingsChanged = 39;
    const refresh = 37;
    for (final option in [settingsChanged, refresh]) {
      if (notify(0, option, nullptr, 0) == 0) {
        debugPrint('WinINet 刷新失败：$option');
      }
    }
  } finally {
    library.close();
  }
}
