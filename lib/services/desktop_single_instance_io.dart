import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'platform_adapter_io.dart';

/// Ensures only one desktop instance runs. A second launch asks the primary
/// instance to show its window and then exits.
class DesktopSingleInstance {
  static const _magic = 'CLASHX_SHOW_WINDOW';
  static const _ack = 'CLASHX_OK';

  static RandomAccessFile? _lock;
  static ServerSocket? _server;
  static File? _portFile;

  static bool get _isDesktop =>
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static late Directory _directory;

  static File _portFilePath() => File(p.join(_directory.path, 'desktop.port'));

  static Future<bool> acquirePrimary() async {
    if (!_isDesktop) return true;
    try {
      _directory = Directory(await PlatformAdapter.appDataDir());
      await _directory.create(recursive: true);
      final lock = File(p.join(_directory.path, 'desktop.lock'));
      if (await Link(lock.path).exists()) return false;
      final raf = await lock.open(mode: FileMode.append);
      try {
        await raf.lock(FileLock.exclusive);
      } on FileSystemException {
        await raf.close();
        return false;
      }
      _lock = raf;
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static Future<String> _readLine(Socket socket, Duration timeout) => socket
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first
      .timeout(timeout);

  static Future<void> startServer(Future<void> Function() onActivate) async {
    if (_lock == null) return;
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      final portFile = _portFilePath();
      _portFile = portFile;
      await PlatformAdapter.writeText(portFile.path, '${server.port}');
      server.listen((socket) async {
        try {
          final line = await _readLine(socket, const Duration(seconds: 2));
          if (line.trim() == _magic) {
            socket.write('$_ack\n');
            await socket.flush();
            await onActivate();
          }
        } catch (_) {
        } finally {
          try {
            await socket.close();
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  static Future<bool> activateExisting() async {
    if (!_isDesktop) return false;
    final portFile = _portFilePath();
    for (var attempt = 0; attempt < 50; attempt++) {
      try {
        if (await portFile.exists()) {
          final port = int.tryParse((await portFile.readAsString()).trim());
          if (port != null && port > 0 && port <= 65535) {
            final socket = await Socket.connect(
              InternetAddress.loopbackIPv4,
              port,
              timeout: const Duration(milliseconds: 250),
            );
            try {
              socket.write('$_magic\n');
              await socket.flush();
              final response = await _readLine(
                socket,
                const Duration(milliseconds: 900),
              );
              if (response.trim() == _ack) return true;
            } catch (_) {
            } finally {
              socket.destroy();
            }
          }
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  static Future<void> dispose() async {
    // Delete synchronously before the first await: desktop exit tears the
    // process down immediately after calling dispose().
    final portFile = _portFile;
    _portFile = null;
    if (portFile != null) {
      try {
        if (portFile.existsSync()) portFile.deleteSync();
      } catch (_) {}
    }
    final server = _server;
    _server = null;
    try {
      await server?.close();
    } catch (_) {}
    try {
      await _lock?.unlock();
    } catch (_) {}
    try {
      await _lock?.close();
    } catch (_) {}
    _lock = null;
  }

  static Future<void> exitApp(int code) async {
    exit(code);
  }
}
