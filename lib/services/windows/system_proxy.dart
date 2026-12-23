import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint, mapEquals;
import 'package:win32/win32.dart' as win;

import '../system_proxy.dart';

/// WinINet's default LAN connection, not WinHTTP or a dial-up/VPN profile.
/// ProxyEnable/ProxyServer alone cannot suspend or restore PAC and WPAD.
class WindowsProxy extends ProxyBackend {
  WindowsProxy({this.query = _query, this.update = _update});

  Future<T> _run<T>(T Function() operation) =>
      query == _query && update == _update
      ? Isolate.run(operation)
      : Future.sync(operation);

  final ProxyValues Function() query;
  final void Function(ProxyValues) update;
  static const _service = 'LAN';

  @override
  List<List<String>> get endpoints => const [
    ['flags', 'server', 'pac'],
  ];

  @override
  bool mayUseLoopback(ProxyValues live, List<String> endpoint, int port) {
    // PROXY_TYPE_PROXY can remain set alongside PAC or WPAD. A per-protocol
    // list can also retain our endpoint for just one protocol.
    final flags = live['flags'];
    final server = live['server'];
    if (flags is! int || (flags & 2) == 0 || server is! String) return false;
    for (final item in server.split(RegExp(r'[;\s]+'))) {
      final value = item.replaceFirst(RegExp(r'^[a-zA-Z0-9]+='), '');
      final uri = Uri.tryParse(value.contains('://') ? value : '//$value');
      if (uri != null && uri.port == port && isLoopbackProxyHost(uri.host)) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<ProxyServices> read(Set<String>? services) async => {
    _service: await _run(query),
  };

  @override
  ProxyValues takeover(String service, ProxyValues original, int port) {
    final flags = original['flags'];
    checkProxyState(
      service == _service && flags is int && flags >= 0 && flags <= 15,
    );
    for (final key in ['server', 'pac']) {
      final value = original[key];
      checkProxyState(
        value == null || (value is String && !value.contains('\x00')),
      );
    }
    // PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY. Do not change the bypass list.
    return {'flags': 3, 'server': '127.0.0.1:$port', 'pac': null};
  }

  @override
  Future<void> write(ProxyServices expected, ProxyServices next) => _run(() {
    checkProxyUnchanged(mapEquals(query(), expected[_service]));
    update(next[_service]!);
  });

  // PAC URLs and Windows proxy strings may contain credentials. Never write
  // the journal as plaintext or fall back to an unprotected file on failure.
  static FileProxyStorage storage(Future<String> Function() directory) =>
      FileProxyStorage(
        directory,
        protect: (data) => _dpapi(data, true),
        unprotect: (data) => _dpapi(data, false),
      );
}

Uint8List _dpapi(Uint8List data, bool protect) => using((arena) {
  final input = arena<win.CRYPT_INTEGER_BLOB>();
  final output = arena<win.CRYPT_INTEGER_BLOB>();
  input.ref
    ..cbData = data.length
    ..pbData = arena<Uint8>(data.length);
  input.ref.pbData.asTypedList(data.length).setAll(0, data);
  const noUI = 1; // CRYPTPROTECT_UI_FORBIDDEN; current user only.
  win.GetLastError();
  final ok = protect
      ? win.CryptProtectData(
          input,
          nullptr,
          nullptr,
          nullptr,
          nullptr,
          noUI,
          output,
        )
      : win.CryptUnprotectData(
          input,
          nullptr,
          nullptr,
          nullptr,
          nullptr,
          noUI,
          output,
        );
  if (ok == 0) throw OSError('无法保护或读取系统代理备份', win.GetLastError());
  try {
    return Uint8List.fromList(output.ref.pbData.asTypedList(output.ref.cbData));
  } finally {
    win.LocalFree(output.ref.pbData);
  }
});

// INTERNET_PER_CONN_OPTION_LISTW and INTERNET_PER_CONN_OPTIONW. The union's
// FILETIME member matters for native alignment even though we do not use it.
final class _OptionList extends Struct {
  @Uint32()
  external int size;
  external Pointer<Utf16> connection;
  @Uint32()
  external int count;
  @Uint32()
  external int error;
  external Pointer<_Option> options;
}

final class _Option extends Struct {
  @Uint32()
  external int key;
  external _Value value;
}

final class _Value extends Union {
  @Uint32()
  external int flags;
  external Pointer<Utf16> text;
  external win.FILETIME time;
}

const _perConnection = 75; // INTERNET_OPTION_PER_CONNECTION_OPTION
final _wininet = using((arena) {
  final path = arena<Uint16>(32768).cast<Utf16>();
  final length = win.GetSystemDirectory(path, 32768);
  if (length == 0 || length >= 32768) throw const OSError('无法定位 WinINet');
  return DynamicLibrary.open('${path.toDartString()}\\wininet.dll');
});

Pointer<_OptionList> _list(Arena arena, {required bool read}) {
  final list = arena<_OptionList>();
  list.ref
    ..size = sizeOf<_OptionList>()
    ..count = 3
    ..options = arena<_Option>(3);
  final options = list.ref.options;
  // Query FLAGS_UI, not the transient flags after automatic detection. The
  // documented setter for these UI flags is INTERNET_PER_CONN_FLAGS.
  options[0].key = read ? 10 : 1;
  options[1].key = 2; // PROXY_SERVER
  options[2].key = 4; // AUTOCONFIG_URL
  return list;
}

ProxyValues _query() => using((arena) {
  final query = _wininet
      .lookupFunction<
        Int32 Function(IntPtr, Uint32, Pointer<Void>, Pointer<Uint32>),
        int Function(int, int, Pointer<Void>, Pointer<Uint32>)
      >('InternetQueryOptionW');
  final list = _list(arena, read: true);
  final size = arena<Uint32>()..value = list.ref.size;
  final options = list.ref.options;
  String? text(int index) {
    final ptr = options[index].value.text;
    if (ptr == nullptr) return null;
    final value = ptr.toDartString();
    return value.isEmpty ? null : value;
  }

  try {
    win.GetLastError();
    if (query(0, _perConnection, list.cast(), size) == 0) {
      throw OSError('读取系统代理失败', win.GetLastError());
    }
    return {'flags': options[0].value.flags, 'server': text(1), 'pac': text(2)};
  } finally {
    for (final index in [1, 2]) {
      final ptr = options[index].value.text;
      if (ptr != nullptr) win.GlobalFree(ptr);
    }
  }
});

void _update(ProxyValues values) => using((arena) {
  final set = _wininet
      .lookupFunction<
        Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32),
        int Function(int, int, Pointer<Void>, int)
      >('InternetSetOptionW');
  final list = _list(arena, read: false);
  final options = list.ref.options;
  options[0].value.flags = values['flags'] as int;
  options[1].value.text = (values['server'] as String? ?? '').toNativeUtf16(
    allocator: arena,
  );
  options[2].value.text = (values['pac'] as String? ?? '').toNativeUtf16(
    allocator: arena,
  );
  win.GetLastError();
  if (set(0, _perConnection, list.cast(), list.ref.size) == 0) {
    throw OSError('写入系统代理失败', win.GetLastError());
  }
  // SETTINGS_CHANGED then REFRESH, synchronously, even on fast quit.
  for (final option in [39, 37]) {
    if (set(0, option, nullptr, 0) == 0) debugPrint('WinINet 刷新失败：$option');
  }
});
