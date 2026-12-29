import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode, visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/models.dart' show CoreException;
import 'linux/system_proxy.dart';
import 'macos/core_process.dart';
import 'macos/system_proxy.dart';
import 'private_file_io.dart';
import 'system_proxy.dart';
import 'windows/core_process.dart';
import 'windows/system_proxy.dart';

class _CoreProc {
  _CoreProc({this.process, this.windows, this.mac, required this.elevated});

  final Process? process;
  final WindowsCoreProcess? windows;
  final MacCoreProcess? mac;
  final bool elevated;
  int? _exitCode;
  int? get exitCode => windows?.exitCode ?? _exitCode;
  int? get pid => windows?.pid ?? mac?.pid ?? process?.pid;
  bool exiting = false;
  Directory? bootstrap;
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

  @visibleForTesting
  static Future<MacCoreProcess> Function(String, List<String>)?
  macLaunchOverride;

  static bool get elevatedUsesSameHome => Platform.isWindows;
  static StreamSubscription<bool> watchPageVisibility(
    void Function(bool) onChange,
  ) => throw UnsupportedError('仅 Web 使用浏览器可见性');
  static String? get browserTab => null;
  static set browserTab(String tab) {}

  static Future<String?> findCoreBinary() async {
    final exeName = Platform.isWindows ? 'clashx-core.exe' : 'clashx-core';
    final candidates = <String>[];

    if (!kReleaseMode) {
      const definePath = String.fromEnvironment('CLASHX_CORE_BIN');
      if (definePath.isNotEmpty) candidates.add(definePath);
      final envPath = Platform.environment['CLASHX_CORE_BIN'];
      if (envPath != null && envPath.isNotEmpty) candidates.add(envPath);
    }

    final exeDir = File(Platform.resolvedExecutable).parent;
    candidates.add(p.join(exeDir.path, exeName));
    if (Platform.isMacOS) {
      candidates.add(p.join(exeDir.parent.path, 'Resources', exeName));
    }
    if (Platform.isLinux) {
      candidates.add(p.join(exeDir.path, '..', 'lib', 'clashx', exeName));
      candidates.add(p.join(exeDir.path, '..', 'share', 'clashx', exeName));
    }

    if (!kReleaseMode) {
      candidates.add(p.join(Directory.current.path, 'core', 'bin', exeName));
    }

    for (final path in candidates) {
      final file = File(path);
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file) {
        return file.absolute.path;
      }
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

  static Future<int> pickFreePort({
    bool udp = false,
    int? preferred,
    int? excluding,
    String host = '127.0.0.1',
  }) async {
    if (preferred != null &&
        preferred > 0 &&
        preferred <= 65535 &&
        preferred != excluding &&
        await _probePort(preferred, udp: udp, host: host) != null) {
      return preferred;
    }
    for (var attempt = 0; attempt < 64; attempt++) {
      final port = await _probePort(0, udp: udp, host: host);
      if (port != null && port != excluding) return port;
      // Windows can transiently reject the matching UDP bind.
      if (attempt >= 7) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
    throw const SocketException('无法分配本地端口');
  }

  static Future<String> appDataDir() async {
    if (dataDirOverride != null) return dataDirOverride!;
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'ClashX');
  }

  static Future<void> writeText(String path, String content) =>
      writePrivateFile(File(path), utf8.encode(content));

  static List<String> coreArguments({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secretFile,
    String seedHome = '',
  }) => <String>[
    '--home',
    homeDir,
    '--config',
    configPath,
    '--controller',
    controller,
    '--secret-file',
    secretFile,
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
      throw CoreException('找不到内核程序 clashx-core，请先构建内核或重新安装 Clash-X');
    }
    await Directory(homeDir).create(recursive: true);
    final temp = await File(configPath).parent.createTemp('.control-');
    try {
      final ticket = File(p.join(temp.path, 'credential'));
      await writePrivateFile(ticket, utf8.encode(secret));
      final args = coreArguments(
        homeDir: homeDir,
        configPath: configPath,
        controller: controller,
        secretFile: ticket.path,
        seedHome: seedHome,
      );
      await _spawn(binary, args, controller, elevated, onExit);
      _procs[controller]!.bootstrap = temp;
    } catch (_) {
      await removeStaging(temp);
      rethrow;
    }
  }

  static Future<void> releaseBootstrap(String controller) async {
    final entry = _procs[controller];
    if (entry?.bootstrap case final temp?) {
      entry!.bootstrap = null;
      await removeStaging(temp);
    }
  }

  static Future<void> _spawn(
    String binary,
    List<String> args,
    String controller,
    bool elevated,
    void Function() onExit,
  ) async {
    final workDir = File(binary).parent.path;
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
        throw CoreException('启动内核失败：${e.message}');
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

    final macLaunch = macLaunchOverride;
    if (Platform.isMacOS || macLaunch != null) {
      final mac = await (macLaunch ?? MacCoreProcess.start)(binary, args);
      _procs[controller] = _CoreProc(mac: mac, elevated: true);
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
        throw CoreException('无法请求管理员权限（需要 pkexec）：${e.message}');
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

  static Future<int?> _requestShutdown(
    String controller,
    String secret, {
    required Duration timeout,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => 'DIRECT';
    Future<int> send() async {
      final request = await client.postUrl(
        Uri.http(controller, '/cx/shutdown'),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    }

    try {
      return await send().timeout(timeout);
    } on IOException {
      // A closing core may tear down the HTTP connection before replying.
      return null;
    } on TimeoutException {
      return null;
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
    await releaseBootstrap(controller);
    if (!identical(_procs[controller], entry)) return;
    final windows = entry.windows;
    final mac = entry.mac;
    if (entry.exitCode == null && (mac == null || !await mac.exited)) {
      final status = await _requestShutdown(
        controller,
        secret,
        timeout: fast
            ? const Duration(milliseconds: 350)
            : const Duration(seconds: 2),
      );
      if (mac != null) {
        if (status != null &&
            status != HttpStatus.noContent &&
            !await mac.exited) {
          throw CoreException('提权内核未接受退出请求（HTTP $status），请重试');
        }
        await mac.waitForExit();
      } else if (windows != null) {
        final elapsed = Stopwatch()..start();
        final timeout = Duration(milliseconds: fast ? 500 : 2000);
        while (identical(_procs[controller], entry) && !windows.exited) {
          if (elapsed.elapsed >= timeout) {
            throw CoreException('等待提权内核退出超时，请稍后重试');
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      } else {
        final proc = entry.process!;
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

  static ({String? message, String? kind}) coreStartupFailure(
    String controller,
  ) {
    const messagePrefix = 'INIT_ERROR:';
    const kindPrefix = 'INIT_ERROR_CODE:';
    String? message;
    String? kind;
    final lines = _procs[controller]?.output.reversed ?? const <String>[];
    for (final line in lines) {
      if (message == null && line.startsWith(messagePrefix)) {
        message = line.substring(messagePrefix.length).trim();
      } else if (kind == null && line.startsWith(kindPrefix)) {
        kind = line.substring(kindPrefix.length).trim();
      }
      if (message != null && kind != null) break;
    }
    return (message: message, kind: kind);
  }

  static int? coreExitCode(String controller) => _procs[controller]?.exitCode;

  static Future<bool> coreExited(String controller) async {
    final entry = _procs[controller];
    if (entry == null || entry.exitCode != null) return true;
    final mac = entry.mac;
    return mac != null && await mac.exited;
  }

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
      // Do not let an overdue setter complete after the rollback starts.
      proc.kill(ProcessSignal.sigkill);
      await proc.exitCode;
      rethrow;
    }
  }

  static final _proxy = ProxyOwnership(
    Platform.isWindows
        ? WindowsProxy()
        : Platform.isMacOS
        ? MacProxy()
        : LinuxProxy(_gsettings),
    Platform.isWindows
        ? WindowsProxy.storage(appDataDir)
        : FileProxyStorage(appDataDir),
  );

  static Future<String> _gsettings(List<String> args) async {
    final result = await _runProcessTimed(
      'gsettings',
      args,
      const Duration(seconds: 3),
    );
    if (result.exitCode != 0) throw CoreException('读写 GNOME 系统代理失败');
    return result.stdout as String;
  }

  static Future<void> setSystemProxy({
    required bool enable,
    required String host,
    required int port,
    bool fast = false,
  }) async {
    // Flutter tests must inject a writer/backend, never access the user's
    // proxy settings, recovery file or authorization prompt.
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      if (enable) throw StateError('Tests must inject a system proxy writer');
      return;
    }
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
      throw CoreException('当前平台不支持设置系统代理');
    }
    await _proxy.set(enable: enable, host: host, port: port, fast: fast);
  }
}
