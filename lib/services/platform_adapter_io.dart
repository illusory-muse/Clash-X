import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'platform_types.dart';

class _CoreProc {
  _CoreProc({this.process, required this.elevated});

  final Process? process;
  final bool elevated;
  int? exitCode;
  bool exiting = false;
  final List<String> output = [];
  void Function()? onExit;

  void addLine(String line) {
    if (line.trim().isEmpty) return;
    output.add(line);
    if (output.length > 80) output.removeAt(0);
  }
}

class PlatformAdapter {
  static final Map<String, _CoreProc> _procs = {};

  /// Called when a supervised core process exits without stopCore() removing
  /// it first. The controller uses this to auto-restart crashed cores.
  static void Function(String controller)? onCoreExit;

  @visibleForTesting
  static String? dataDirOverride;

  static bool get supportsLocalCore =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  static bool get elevatedUsesSameHome => Platform.isWindows;

  static Future<String?> findCoreBinary() async {
    final exeName = Platform.isWindows ? 'clashx-core.exe' : 'clashx-core';
    final candidates = <String>[];

    const definePath = String.fromEnvironment('CLASHX_CORE_BIN');
    if (definePath.isNotEmpty) candidates.add(definePath);
    final envPath = Platform.environment['CLASHX_CORE_BIN'];
    if (envPath != null && envPath.isNotEmpty) candidates.add(envPath);

    final exeDir = File(Platform.resolvedExecutable).parent;
    candidates.add(p.join(exeDir.path, exeName));
    if (Platform.isMacOS) {
      candidates.add(p.join(exeDir.parent.path, 'Resources', exeName));
    }
    if (Platform.isLinux) {
      candidates.add(p.join(exeDir.path, '..', 'lib', 'clashx', exeName));
      candidates.add(p.join(exeDir.path, '..', 'share', 'clashx', exeName));
    }

    Directory? cursor;
    try {
      cursor = Directory.current;
    } catch (_) {
      cursor = null;
    }
    for (var i = 0; i < 7 && cursor != null; i++) {
      candidates.add(p.join(cursor.path, 'core', 'bin', exeName));
      final parent = cursor.parent.path;
      cursor = parent == cursor.path ? null : Directory(parent);
    }
    cursor = exeDir;
    for (var i = 0; i < 7 && cursor != null; i++) {
      candidates.add(p.join(cursor.path, 'core', 'bin', exeName));
      final parent = cursor.parent.path;
      cursor = parent == cursor.path ? null : Directory(parent);
    }

    for (final path in candidates) {
      final file = File(path);
      if (await file.exists()) return file.absolute.path;
    }
    return null;
  }

  static Future<List<String>> lanIPv4s() async {
    final scored = <MapEntry<int, String>>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        final virtual =
            name.startsWith('docker') ||
            name.startsWith('br-') ||
            name.startsWith('veth') ||
            name.startsWith('virbr') ||
            name.startsWith('tun') ||
            name.startsWith('utun') ||
            name.contains('mihomo') ||
            name.contains('clash') ||
            name.startsWith('lo');
        if (virtual) continue;
        for (final addr in iface.addresses) {
          if (addr.isLoopback || addr.isLinkLocal) continue;
          final ip = addr.address;
          final score = ip.startsWith('192.168.')
              ? 0
              : ip.startsWith('10.')
              ? 1
              : ip.startsWith('172.')
              ? 2
              : 3;
          scored.add(MapEntry(score, ip));
        }
      }
    } catch (_) {
      // Fall through to the empty result.
    }
    scored.sort((a, b) => a.key.compareTo(b.key));
    final seen = <String>{};
    final out = <String>[];
    for (final entry in scored) {
      if (seen.add(entry.value)) out.add(entry.value);
    }
    return out;
  }

  static Future<bool> isPortFree(int port) async {
    if (port <= 0 || port > 65535) return false;
    try {
      final socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await socket.close();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<int> pickFreePort() async {
    for (var i = 0; i < 8; i++) {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      if (port > 0) return port;
    }
    return 0;
  }

  static Future<String> appDataDir() async {
    if (dataDirOverride != null) return dataDirOverride!;
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'ClashX');
  }

  static Future<void> ensureDir(String path) async {
    await Directory(path).create(recursive: true);
  }

  static Future<void> writeText(String path, String content) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
  }

  static Future<String?> readText(String path) async {
    try {
      return await File(path).readAsString();
    } catch (_) {
      return null;
    }
  }

  static Future<String> readPickedFile(String? path, Uint8List? bytes) async {
    if (bytes != null && bytes.isNotEmpty) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    if (path != null && path.isNotEmpty) {
      return File(path).readAsString();
    }
    throw Exception('未能读取所选文件');
  }

  static String _shQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

  static String _psSingle(String value) => "'${value.replaceAll("'", "''")}'";

  static String _psArg(String value) => '"${value.replaceAll('"', '\\"')}"';

  static String _appleScriptEscape(String value) =>
      value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');

  static Future<LocalCoreLaunch> launchCore({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
    required bool elevated,
    String seedHome = '',
  }) async {
    final binary = await findCoreBinary();
    if (binary == null) {
      throw Exception('找不到内核程序 clashx-core，请先构建内核或重新安装 Clash-X');
    }
    await Directory(homeDir).create(recursive: true);
    final args = <String>[
      '--home',
      homeDir,
      '--config',
      configPath,
      '--controller',
      controller,
      '--secret',
      secret,
      '--parent-pid',
      '$pid',
      '--log-file',
      p.join(homeDir, 'core.log'),
      if (seedHome.isNotEmpty) ...['--seed-home', seedHome],
    ];
    final workDir = File(binary).parent.path;
    // Process.start / Process.run need a valid current directory. If the app
    // was launched from a folder that has since been replaced or removed (or
    // an Explorer launch left an unusable cwd), getcwd() fails and starting
    // the core would throw PathNotFoundException. Anchor to the binary folder.
    try {
      Directory.current = workDir;
    } catch (_) {}

    if (!elevated) {
      final Process proc;
      try {
        proc = await Process.start(
          binary,
          args,
          workingDirectory: workDir,
          runInShell: false,
        );
      } on ProcessException catch (e) {
        throw Exception('启动内核失败：${e.message}');
      }
      final entry = _CoreProc(process: proc, elevated: false);
      _procs[controller] = entry;
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(entry.addLine, onError: (_) {});
      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(entry.addLine, onError: (_) {});
      unawaited(
        proc.exitCode.then((code) {
          entry.exitCode = code;
          if (!entry.exiting && identical(_procs[controller], entry)) {
            onCoreExit?.call(controller);
          }
        }),
      );
      return LocalCoreLaunch(pid: proc.pid, elevated: false);
    }

    if (Platform.isWindows) {
      final argList = args.map(_psArg).join(',');
      final script =
          "\$ErrorActionPreference='Stop'; Start-Process -FilePath ${_psSingle(binary)} -ArgumentList @($argList) -Verb RunAs -WindowStyle Hidden";
      final ProcessResult res;
      try {
        res = await Process.run('powershell.exe', [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          script,
        ]);
      } on ProcessException catch (e) {
        throw Exception('无法请求管理员权限：${e.message}');
      }
      if (res.exitCode != 0) {
        final msg = '${res.stderr}'.trim();
        throw Exception(msg.isNotEmpty ? '管理员授权失败：$msg' : '管理员授权被取消');
      }
      _procs[controller] = _CoreProc(elevated: true);
      return const LocalCoreLaunch(elevated: true);
    }

    if (Platform.isMacOS) {
      final command = [binary, ...args].map(_shQuote).join(' ');
      final logPath = p.join(homeDir, 'elevated.log');
      final shell = '$command > ${_shQuote(logPath)} 2>&1 &';
      final script =
          'do shell script "${_appleScriptEscape(shell)}" with administrator privileges';
      final ProcessResult res;
      try {
        res = await Process.run('osascript', ['-e', script]);
      } on ProcessException catch (e) {
        throw Exception('无法请求管理员权限：${e.message}');
      }
      if (res.exitCode != 0) {
        final msg = '${res.stderr}'.trim();
        throw Exception(msg.isNotEmpty ? '管理员授权失败：$msg' : '管理员授权被取消');
      }
      _procs[controller] = _CoreProc(elevated: true);
      return const LocalCoreLaunch(elevated: true);
    }

    if (Platform.isLinux) {
      final Process proc;
      try {
        proc = await Process.start(
          'pkexec',
          [binary, ...args],
          workingDirectory: workDir,
          runInShell: false,
        );
      } on ProcessException catch (e) {
        throw Exception('无法请求管理员权限（需要 pkexec）：${e.message}');
      }
      final entry = _CoreProc(process: proc, elevated: true);
      _procs[controller] = entry;
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(entry.addLine, onError: (_) {});
      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(entry.addLine, onError: (_) {});
      var exited = false;
      int? code;
      unawaited(
        proc.exitCode.then((value) {
          exited = true;
          code = value;
          entry.exitCode = value;
          if (!entry.exiting && identical(_procs[controller], entry)) {
            onCoreExit?.call(controller);
          }
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (exited && code != 0) {
        _procs.remove(controller);
        final msg = entry.output.join(' ').trim();
        throw Exception(msg.isNotEmpty ? '管理员授权失败：$msg' : '管理员授权被取消或失败');
      }
      return LocalCoreLaunch(pid: proc.pid, elevated: true);
    }

    throw Exception('当前平台不支持管理员模式启动内核');
  }

  static Future<void> _requestShutdown(
    String controller,
    String secret, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final base = controller.startsWith('http')
        ? controller
        : 'http://$controller';
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client
          .postUrl(Uri.parse('$base/cx/shutdown'))
          .timeout(timeout);
      if (secret.isNotEmpty) {
        request.headers.set('Authorization', 'Bearer $secret');
      }
      final response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
    } catch (_) {
      // The core may already be gone; fall back to the process handle below.
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> stopCore({
    required String controller,
    required String secret,
    required bool elevated,
    bool fast = false,
  }) async {
    _procs[controller]?.exiting = true;
    await _requestShutdown(
      controller,
      secret,
      timeout: fast
          ? const Duration(milliseconds: 350)
          : const Duration(seconds: 2),
    );
    final entry = _procs.remove(controller);
    if (entry == null) return;
    final proc = entry.process;
    if (proc == null) {
      await Future<void>.delayed(
        Duration(milliseconds: fast ? 450 : 350),
      );
      return;
    }
    try {
      await proc.exitCode.timeout(
        Duration(milliseconds: fast ? 650 : 1800),
      );
    } catch (_) {
      if (!entry.elevated) {
        proc.kill(ProcessSignal.sigterm);
        try {
          await proc.exitCode.timeout(const Duration(milliseconds: 400));
        } catch (_) {
          proc.kill();
        }
      }
    }
  }

  static String? coreOutput(String controller) {
    final entry = _procs[controller];
    if (entry == null || entry.output.isEmpty) return null;
    return entry.output.join('\n');
  }

  static int? coreExitCode(String controller) => _procs[controller]?.exitCode;

  static int? corePid(String controller) => _procs[controller]?.process?.pid;

  static void disposeAll() {
    for (final entry in _procs.values) {
      entry.exiting = true;
      final proc = entry.process;
      if (proc != null && !entry.elevated) {
        try {
          proc.kill();
        } catch (_) {}
      }
    }
    _procs.clear();
  }

  static void forceExit() {
    exit(0);
  }

  static Future<ProcessResult> _runProcessTimed(
    String executable,
    List<String> args,
    Duration timeout,
  ) async {
    final proc = await Process.start(executable, args);
    final outFuture = proc.stdout.transform(utf8.decoder).join();
    final errFuture = proc.stderr.transform(utf8.decoder).join();
    try {
      final code = await proc.exitCode.timeout(timeout);
      return ProcessResult(proc.pid, code, await outFuture, await errFuture);
    } on TimeoutException {
      try {
        proc.kill();
      } catch (_) {}
      rethrow;
    }
  }

  static Future<ProcessResult> _mustRun(
    String executable,
    List<String> args,
    String action, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final ProcessResult result;
    try {
      result = await _runProcessTimed(executable, args, timeout);
    } on ProcessException catch (e) {
      throw Exception('$action 失败：${e.message}');
    } on TimeoutException {
      throw Exception('$action 超时');
    }
    if (result.exitCode != 0) {
      final msg = '${result.stderr}'.trim().isNotEmpty
          ? '${result.stderr}'.trim()
          : '${result.stdout}'.trim();
      throw Exception(msg.isNotEmpty ? '$action 失败：$msg' : '$action 失败');
    }
    return result;
  }

  static Future<void> _setWindowsProxy(
    bool enable,
    String host,
    int port, {
    bool fast = false,
  }) async {
    const key =
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
    await _mustRun('reg', [
      'add',
      key,
      '/v',
      'ProxyEnable',
      '/t',
      'REG_DWORD',
      '/d',
      enable ? '1' : '0',
      '/f',
    ], '写入系统代理设置');
    if (enable) {
      await _mustRun('reg', [
        'add',
        key,
        '/v',
        'ProxyServer',
        '/t',
        'REG_SZ',
        '/d',
        '$host:$port',
        '/f',
      ], '写入代理服务器地址');
    }
    const refresh = r'''
$sig = '[DllImport("wininet.dll", SetLastError = true)] public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);'
Add-Type -Namespace ClashXWinInet -Name Native -MemberDefinition $sig
[ClashXWinInet.Native]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null
[ClashXWinInet.Native]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null
''';
    final args = ['-NoProfile', '-NonInteractive', '-Command', refresh];
    if (fast) {
      // Registry restoration is already complete; let WinINet refresh finish
      // without blocking application exit.
      try {
        final proc = await Process.start('powershell.exe', args);
        unawaited(proc.stdout.drain<void>());
        unawaited(proc.stderr.drain<void>());
        unawaited(proc.exitCode);
      } catch (_) {}
      return;
    }
    try {
      await _mustRun(
        'powershell.exe',
        args,
        '刷新系统代理',
        timeout: const Duration(seconds: 3),
      );
    } catch (_) {
      // The registry values are already written; refresh failure is non-fatal.
    }
  }

  static Future<void> _setMacProxy(bool enable, String host, int port) async {
    final list = await _mustRun('networksetup', [
      '-listallnetworkservices',
    ], '读取网络服务列表');
    final lines = '${list.stdout}'
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .skip(1)
        .where((e) => !e.startsWith('*'))
        .toList();
    if (lines.isEmpty) {
      throw Exception('未找到可用的网络服务');
    }
    final commands = <String>[];
    for (final service in lines) {
      final q = _shQuote(service);
      if (enable) {
        commands.add('networksetup -setwebproxy $q $host $port');
        commands.add('networksetup -setsecurewebproxy $q $host $port');
        commands.add('networksetup -setsocksfirewallproxy $q $host $port');
      } else {
        commands.add('networksetup -setwebproxystate $q off');
        commands.add('networksetup -setsecurewebproxystate $q off');
        commands.add('networksetup -setsocksfirewallproxystate $q off');
      }
    }
    final script =
        'do shell script "${_appleScriptEscape(commands.join('; '))}" with administrator privileges';
    final ProcessResult res;
    try {
      res = await Process.run('osascript', ['-e', script]);
    } on ProcessException catch (e) {
      throw Exception('设置系统代理失败：${e.message}');
    }
    if (res.exitCode != 0) {
      final msg = '${res.stderr}'.trim();
      throw Exception(msg.isNotEmpty ? '设置系统代理失败：$msg' : '设置系统代理被取消');
    }
  }

  static Future<void> _setLinuxProxy(bool enable, String host, int port) async {
    Future<void> gset(List<String> args) async {
      await _mustRun('gsettings', ['set', ...args], '设置系统代理');
    }

    if (enable) {
      await gset(['org.gnome.system.proxy', 'mode', 'manual']);
      await gset(['org.gnome.system.proxy.http', 'host', host]);
      await gset(['org.gnome.system.proxy.http', 'port', '$port']);
      await gset(['org.gnome.system.proxy.https', 'host', host]);
      await gset(['org.gnome.system.proxy.https', 'port', '$port']);
      await gset(['org.gnome.system.proxy.socks', 'host', host]);
      await gset(['org.gnome.system.proxy.socks', 'port', '$port']);
    } else {
      await gset(['org.gnome.system.proxy', 'mode', 'none']);
    }
  }

  static Future<void> setSystemProxy({
    required bool enable,
    required String host,
    required int port,
    bool fast = false,
  }) async {
    if (Platform.isWindows) {
      await _setWindowsProxy(enable, host, port, fast: fast);
      return;
    }
    if (Platform.isMacOS) {
      await _setMacProxy(enable, host, port);
      return;
    }
    if (Platform.isLinux) {
      await _setLinuxProxy(enable, host, port);
      return;
    }
    throw Exception('当前平台不支持设置系统代理');
  }
}
