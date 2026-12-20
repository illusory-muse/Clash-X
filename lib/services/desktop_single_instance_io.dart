import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Ensures only one desktop instance runs. A second launch asks the primary
/// instance to show its window and then exits.
class DesktopSingleInstance {
  static const _magic = 'CLASHX_SHOW_WINDOW';
  static const _ack = 'CLASHX_OK';

  static RandomAccessFile? _lock;
  static ServerSocket? _server;
  static File? _portFile;
  static bool _supported = false;

  static bool get _isDesktop =>
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static File _lockFile() =>
      File(p.join(Directory.systemTemp.path, 'clashx_desktop.lock'));

  static File _portFilePath() =>
      File(p.join(Directory.systemTemp.path, 'clashx_desktop.port'));

  static Future<bool> acquirePrimary() async {
    if (!_isDesktop) return true;
    _supported = true;
    try {
      final raf = await _lockFile().open(mode: FileMode.append);
      try {
        await raf.lock(FileLock.exclusive);
      } on FileSystemException {
        await raf.close();
        return false;
      }
      _lock = raf;
      return true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> startServer(Future<void> Function() onActivate) async {
    if (!_supported || _lock == null) return;
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      final portFile = _portFilePath();
      _portFile = portFile;
      await portFile.writeAsString('${server.port}', flush: true);
      server.listen((socket) async {
        try {
          final line = await socket
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first
              .timeout(const Duration(seconds: 2));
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
    if (!_supported) return false;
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
              final response = await socket
                  .cast<List<int>>()
                  .transform(utf8.decoder)
                  .transform(const LineSplitter())
                  .first
                  .timeout(const Duration(milliseconds: 900));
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
