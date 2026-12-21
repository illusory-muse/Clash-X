import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'windows/core_process.dart';
import 'windows/system_proxy.dart';

class _CoreProc {
  _CoreProc({this.process, this.windows, required this.elevated});

  final Process? process;
  final WindowsCoreProcess? windows;
  final bool elevated;
  int? _exitCode;
  int? get exitCode => windows?.exitCode ?? _exitCode;
  int? get pid => windows?.pid ?? process?.pid;
  bool exiting = false;
  final List<String> output = [];

  void addLine(String line) {
    if (line.trim().isEmpty) return;
    output.add(line);
    if (output.length > 80) output.removeAt(0);
  }
}

class PlatformAdapter {
  static final Map<String, _CoreProc> _procs = {};

  @visibleForTesting
  static String? dataDirOverride;

  @visibleForTesting
  static Future<List<String>> Function()? lanIPv4sOverride;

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

    void addAncestors(Directory? start) {
      var cursor = start;
      for (var i = 0; i < 7 && cursor != null; i++) {
        candidates.add(p.join(cursor.path, 'core', 'bin', exeName));
        final parent = cursor.parent.path;
        cursor = parent == cursor.path ? null : Directory(parent);
      }
    }

    try {
      addAncestors(Directory.current);
    } catch (_) {}
    addAncestors(exeDir);

    for (final path in candidates) {
      final file = File(path);
      if (await file.exists()) return file.absolute.path;
    }
    return null;
  }

  static Future<List<String>> lanIPv4s() async {
    final override = lanIPv4sOverride;
    if (override != null) return override();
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

  static Future<int?> _probePort(
    int port, {
    required bool udp,
    String host = '127.0.0.1',
  }) async {
    ServerSocket? tcp;
    try {
      tcp = await ServerSocket.bind(host, port);
      if (udp) {
        final datagram = await RawDatagramSocket.bind(
          host,
          tcp.port,
          reuseAddress: false,
        );
        datagram.close();
      }
      return tcp.port;
    } on SocketException {
      return null;
    } finally {
      await tcp?.close();
    }
  }

  static Future<bool> isPortFree(int port) async =>
      port > 0 && port <= 65535 && await _probePort(port, udp: false) != null;

  static Future<int> pickFreePort({
    bool udp = false,
    int? preferred,
    Iterable<int> fallbacks = const [],
    int? excluding,
    String host = '127.0.0.1',
  }) async {
    final candidates = <int>{if (preferred != null) preferred, ...fallbacks};
    for (final port in candidates) {
      if (port > 0 &&
          port <= 65535 &&
          port != excluding &&
          await _probePort(port, udp: udp, host: host) != null) {
        return port;
      }
    }
    for (var i = 0; i < 8; i++) {
      final port = await _probePort(0, udp: udp, host: host);
      if (port != null && port != excluding) return port;
    }
    throw const SocketException('无法分配本地端口');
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
    final staging = await file.parent.createTemp('.runtime-');
    try {
      final next = File(p.join(staging.path, 'config.yaml'));
      await next.writeAsString(content, flush: true);
      await next.rename(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  static Future<String?> readText(String path) async {
    try {
      return await File(path).readAsString();
    } catch (_) {
      return null;
    }
  }

  static String _shQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

  static String _appleScriptEscape(String value) =>
      value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');

  static List<String> coreArguments({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
    String seedHome = '',
  }) => <String>[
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

  static Future<void> launchCore({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
    required bool elevated,
    required void Function() onExit,
    String seedHome = '',
  }) async {
    final binary = await findCoreBinary();
    if (binary == null) {
      throw Exception('找不到内核程序 clashx-core，请先构建内核或重新安装 Clash-X');
    }
    await Directory(homeDir).create(recursive: true);
    final args = coreArguments(
      homeDir: homeDir,
      configPath: configPath,
      controller: controller,
      secret: secret,
      seedHome: seedHome,
    );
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
      _trackProcess(controller, proc, false, onExit);
      return;
    }

    if (Platform.isWindows) {
      final windows = await WindowsCoreProcess.start(
        binary: binary,
        directory: workDir,
        args: args,
        elevated: true,
      );
      _procs[controller] = _CoreProc(windows: windows, elevated: true);
      return;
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
      return;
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
      final entry = _trackProcess(controller, proc, true, onExit);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (entry.exitCode != null && entry.exitCode != 0) {
        _procs.remove(controller);
        final msg = entry.output.join(' ').trim();
        throw Exception(msg.isNotEmpty ? '管理员授权失败：$msg' : '管理员授权被取消或失败');
      }
      return;
    }

    throw Exception('当前平台不支持管理员模式启动内核');
  }

  static _CoreProc _trackProcess(
    String controller,
    Process process,
    bool elevated,
    void Function() onExit,
  ) {
    final entry = _CoreProc(process: process, elevated: elevated);
    _procs[controller] = entry;
    for (final output in [process.stdout, process.stderr]) {
      output
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(entry.addLine, onError: (_) {});
    }
    unawaited(
      process.exitCode.then((code) {
        entry._exitCode = code;
        if (!entry.exiting && identical(_procs[controller], entry)) onExit();
      }),
    );
    return entry;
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
    bool fast = false,
  }) async {
    final entry = _procs[controller];
    if (entry == null) return;
    entry.exiting = true;
    final windows = entry.windows;
    if (entry.exitCode == null) {
      await _requestShutdown(
        controller,
        secret,
        timeout: fast
            ? const Duration(milliseconds: 350)
            : const Duration(seconds: 2),
      );
      final proc = entry.process;
      if (proc == null) {
        // macOS launches via AppleScript, which doesn't return a process handle.
        final port = Uri.parse('http://$controller').port;
        final elapsed = Stopwatch()..start();
        final timeout = Duration(milliseconds: fast ? 500 : 2000);
        while (identical(_procs[controller], entry)) {
          final stopped = windows != null
              ? windows.exited
              : await isPortFree(port);
          if (stopped) break;
          if (elapsed.elapsed >= timeout) {
            throw TimeoutException('等待提权内核退出超时');
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      } else {
        try {
          await proc.exitCode.timeout(
            Duration(milliseconds: fast ? 650 : 1800),
          );
        } on TimeoutException {
          if (entry.elevated) rethrow;
          proc.kill(ProcessSignal.sigterm);
          try {
            await proc.exitCode.timeout(const Duration(milliseconds: 400));
          } on TimeoutException {
            proc.kill(ProcessSignal.sigkill);
            await proc.exitCode.timeout(const Duration(milliseconds: 400));
          }
        }
      }
    }
    if (identical(_procs[controller], entry)) {
      _procs.remove(controller);
      windows?.close();
    }
  }

  static String? coreOutput(String controller) {
    final entry = _procs[controller];
    if (entry == null || entry.output.isEmpty) return null;
    return entry.output.join('\n');
  }

  static int? coreExitCode(String controller) => _procs[controller]?.exitCode;

  static int? corePid(String controller) => _procs[controller]?.pid;

  static void disposeAll() {
    for (final entry in _procs.values) {
      entry.exiting = true;
      entry.windows?.close();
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
        'do shell script "set -e; ${_appleScriptEscape(commands.join('; '))}" with administrator privileges';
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
      await gset(['org.gnome.system.proxy.http', 'host', host]);
      await gset(['org.gnome.system.proxy.http', 'port', '$port']);
      await gset(['org.gnome.system.proxy.https', 'host', host]);
      await gset(['org.gnome.system.proxy.https', 'port', '$port']);
      await gset(['org.gnome.system.proxy.socks', 'host', host]);
      await gset(['org.gnome.system.proxy.socks', 'port', '$port']);
      await gset(['org.gnome.system.proxy', 'mode', 'manual']);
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
      await setWindowsProxy(enable, '$host:$port', fast: fast);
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
