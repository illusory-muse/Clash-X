import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

import '../../models/models.dart';

// ShellExecuteExW expects one Windows command line, not a shell script. A run
// of backslashes is doubled only before a quote or the closing delimiter.
String windowsParameters(List<String> args) {
  final beforeQuote = RegExp(r'\\+(?="|$)');
  return args
      .map((arg) {
        if (arg.contains('\x00')) throw const FormatException('启动参数包含空字符');
        final escaped = arg
            .replaceAllMapped(beforeQuote, (m) => m[0]! * 2)
            .replaceAll('"', r'\"');
        return '"$escaped"';
      })
      .join(' ');
}

class WindowsCoreProcess {
  WindowsCoreProcess._(this._handle);

  int _handle;

  int get _openHandle {
    if (_handle == 0) throw StateError('Windows 内核进程句柄已关闭');
    return _handle;
  }

  static Future<WindowsCoreProcess> start({
    required String binary,
    required String directory,
    required List<String> args,
    required bool elevated,
  }) async {
    final parameters = windowsParameters(args);
    // The consent dialog can block until the user responds.
    final handle = await Isolate.run(
      () => _execute(binary, directory, parameters, elevated),
    );
    return WindowsCoreProcess._(handle);
  }

  static int _execute(
    String binary,
    String directory,
    String parameters,
    bool elevated,
  ) {
    const noCloseProcess = 0x40;
    const noAsync = 0x100;
    const noErrorDialogs = 0x400;
    final result = win.CoInitializeEx(
      nullptr,
      win.COINIT_APARTMENTTHREADED | win.COINIT_DISABLE_OLE1DDE,
    );
    if (win.FAILED(result) && result != win.RPC_E_CHANGED_MODE) {
      throw CoreException('初始化 Windows 启动服务失败（$result）');
    }
    try {
      return using((arena) {
        final info = arena<win.SHELLEXECUTEINFO>();
        info.ref
          ..cbSize = sizeOf<win.SHELLEXECUTEINFO>()
          ..fMask = noCloseProcess | noAsync | noErrorDialogs
          ..lpVerb = (elevated ? 'runas' : 'open').toNativeUtf16(
            allocator: arena,
          )
          ..lpFile = binary.toNativeUtf16(allocator: arena)
          ..lpParameters = parameters.toNativeUtf16(allocator: arena)
          ..lpDirectory = directory.toNativeUtf16(allocator: arena)
          ..nShow = win.SW_HIDE;
        // Resolve this isolate's lazy FFI binding before the call whose error we need.
        win.GetLastError();
        if (win.ShellExecuteEx(info) == 0) {
          final code = win.GetLastError();
          if (code == win.ERROR_CANCELLED) throw CoreException('管理员授权已取消');
          throw CoreException('启动内核失败（Windows 错误 $code）');
        }
        final handle = info.ref.hProcess;
        if (handle == 0) throw CoreException('Windows 未返回内核进程句柄');
        return handle;
      });
    } finally {
      if (win.SUCCEEDED(result)) win.CoUninitialize();
    }
  }

  int get pid => win.GetProcessId(_openHandle);

  bool get exited => switch (win.WaitForSingleObject(_openHandle, 0)) {
    win.WAIT_OBJECT_0 => true,
    win.WAIT_TIMEOUT => false,
    _ => throw CoreException('查询内核状态失败（Windows 错误 ${win.GetLastError()}）'),
  };

  int? get exitCode {
    if (!exited) return null;
    return using((arena) {
      final code = arena<Uint32>();
      if (win.GetExitCodeProcess(_openHandle, code) == 0) {
        throw CoreException('查询内核退出码失败（Windows 错误 ${win.GetLastError()}）');
      }
      return code.value;
    });
  }

  void close() {
    if (_handle == 0) return;
    win.CloseHandle(_handle);
    _handle = 0;
  }
}
