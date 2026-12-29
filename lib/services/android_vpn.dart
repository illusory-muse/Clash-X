import 'package:flutter/services.dart';

import '../models/models.dart';

/// Another Activity owns this service now. Do not try to acquire it back.
class AndroidSessionSuperseded extends CoreStopped {
  AndroidSessionSuperseded() : super('Android 内核已由其他界面接管');
}

class AndroidConnection {
  const AndroidConnection(this.controller, this.secret, this.mixedPort);

  final String controller;
  final String secret;
  final int mixedPort;
}

class AndroidVpnState {
  const AndroidVpnState({
    required this.epoch,
    required this.running,
    required this.started,
    required this.vpnActive,
    this.error,
    this.controller,
    this.mixedPort,
    this.perAppMode,
    this.packages = const {},
  });

  final int epoch;
  final bool running;
  final bool started;
  final bool vpnActive;
  final String? error;
  final String? controller;
  final int? mixedPort;
  final String? perAppMode;
  final Set<String> packages;
}

class AndroidRuntime {
  AndroidRuntime(this.yaml, Profile? profile)
    : localProfile = profile?.isSubscription == false;

  final String yaml;
  final bool localProfile;

  Map<String, Object> get _arguments => {
    'yaml': yaml,
    'localProfile': localProfile,
  };
}

class AndroidVpnBridge {
  AndroidVpnBridge(this.lease, this.controller);

  static const MethodChannel _channel = MethodChannel('com.clashx/native');
  final String lease;
  final String controller;

  static Future<T?> _invoke<T>(
    String method, [
    Map<String, Object>? args,
  ]) async {
    try {
      final call = _channel.invokeMethod<T>(method, args);
      // The Android consent dialog belongs to the user, not the IPC deadline.
      if (method == 'prepareVpn') return await call;
      return await call.timeout(
        const Duration(seconds: 25),
        onTimeout: () => throw CoreException('内核服务操作超时'),
      );
    } on PlatformException catch (error) {
      if (error.code == 'session_superseded') throw AndroidSessionSuperseded();
      if (error.code == 'core_stopped') {
        throw CoreStopped(error.message ?? '内核服务已停止');
      }
      if (error.code == 'config_invalid') {
        throw CoreStartupRejected(
          error.message ?? '内核启动失败，请检查配置和端口',
          kind: CoreFailureKind.config,
        );
      }
      throw CoreException(error.message ?? error.code);
    }
  }

  static Future<void> syncCatalog() async {
    if (await _invoke<bool>('syncCatalog') != true) {
      throw CoreException('无法确认 Android 配置库状态');
    }
  }

  static Future<({AndroidConnection? connection, String lease})>
  connection() async {
    final map = await _invoke<Map>('getCoreConnection');
    final lease = map?['lease'];
    if (lease is! String || lease.isEmpty) {
      throw CoreException('无法确认 Android 内核会话');
    }
    if (map case {'controller': null, 'secret': null, 'mixedPort': null}) {
      return (connection: null, lease: lease);
    }
    if (map
        case {
          'controller': String controller,
          'secret': String secret,
          'mixedPort': int mixedPort,
        }
        when secret.isNotEmpty &&
            mixedPort > 0 &&
            mixedPort <= 65535 &&
            _validController(controller)) {
      return (
        connection: AndroidConnection(controller, secret, mixedPort),
        lease: lease,
      );
    }
    throw CoreException('Android 内核控制地址无效');
  }

  static bool _validController(String value) {
    final parts = value.split(':');
    if (parts.length != 2 || parts.first != '127.0.0.1') return false;
    final port = int.tryParse(parts.last);
    return port != null && port > 0 && port <= 65535 && parts.last == '$port';
  }

  Map<String, Object> get _session => {
    'lease': lease,
    'controller': controller,
  };

  Future<void> _command(
    String method, [
    Map<String, Object> args = const {},
  ]) async {
    final ok = await _invoke<bool>(method, {..._session, ...args});
    if (ok != true) throw CoreException('内核服务未确认操作成功');
  }

  static Future<void> repairCatalog(String path) async {
    if (await _invoke<bool>('repairCatalog', {'catalogPath': path}) != true) {
      throw CoreException('无法确认 Android 配置库修复结果');
    }
  }

  Future<void> startCore(String secret, AndroidRuntime runtime) =>
      _command('startCore', {'secret': secret, ...runtime._arguments});

  Future<bool> prepareVpn(int epoch) async =>
      await _invoke<bool>('prepareVpn', {..._session, 'epoch': epoch}) == true;

  Future<void> setVpnEnabled(
    bool enabled,
    int epoch,
    String mode,
    List<String> packages,
  ) => _command('setVpnEnabled', {
    'enabled': enabled,
    'epoch': epoch,
    'perAppMode': mode,
    'packages': packages,
  });

  Future<void> refreshRules(int epoch, String mode, List<String> packages) =>
      _command('refreshRules', {
        'epoch': epoch,
        'perAppMode': mode,
        'packages': packages,
      });

  Future<void> applyConfig(
    int epoch,
    AndroidRuntime runtime,
    String catalogPath,
  ) => _command('applyConfig', {
    'epoch': epoch,
    ...runtime._arguments,
    'catalogPath': catalogPath,
  });

  Future<void> setMode(int epoch, String mode) =>
      _command('setMode', {'epoch': epoch, 'mode': mode});

  Future<void> stopVpn() => _command('stopVpn');

  Future<AndroidVpnState> getState() async {
    final map = await _invoke<Map>('getVpnState', _session);
    if (map?['lease'] is String && map!['lease'] != lease) {
      throw AndroidSessionSuperseded();
    }
    if (map
        case {
          'lease': String _,
          'epoch': int epoch,
          'running': bool running,
          'started': bool started,
          'vpnActive': bool vpnActive,
        }
        when epoch >= 0 &&
            (!started || running) &&
            (!vpnActive || started) &&
            (map['error'] == null || map['error'] is String) &&
            (!started || map['controller'] is String)) {
      final port = map['mixedPort'];
      if (started && (port is! int || port < 1 || port > 65535)) {
        throw CoreException('无法读取 Android 内核监听端口');
      }
      final mode = map['perAppMode'];
      final packages = map['packages'];
      if (vpnActive &&
          (!PerAppRules.modes.contains(mode) ||
              packages is! List ||
              packages.any((p) => p is! String))) {
        throw CoreException('无法读取 Android 分应用代理策略');
      }
      return AndroidVpnState(
        epoch: epoch,
        running: running,
        started: started,
        vpnActive: vpnActive,
        error: map['error'] as String?,
        controller: started ? map['controller'] as String : null,
        mixedPort: started ? port as int : null,
        perAppMode: vpnActive ? mode as String : null,
        packages: vpnActive
            ? Set<String>.of((packages as List).cast<String>())
            : const {},
      );
    }
    throw CoreException('无法读取 Android 内核状态');
  }

  static Future<List<InstalledApp>> getInstalledApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('getInstalledApps');
      if (raw == null) return [];
      final apps = <InstalledApp>[];
      for (final item in raw) {
        if (item is Map) {
          final name = item['name']?.toString() ?? '';
          final pkg = item['packageName']?.toString() ?? '';
          if (pkg.isNotEmpty) {
            final rawIcon = item['icon'];
            apps.add(
              InstalledApp(
                name: name.isEmpty ? pkg : name,
                packageName: pkg,
                iconBytes: rawIcon is Uint8List ? rawIcon : null,
              ),
            );
          }
        }
      }
      return apps;
    } on MissingPluginException {
      return [];
    }
  }
}
