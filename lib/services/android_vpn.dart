import 'package:flutter/services.dart';

import '../models/models.dart';

class AndroidConnection {
  const AndroidConnection(this.controller, this.secret, this.mixedPort);

  final String controller;
  final String secret;
  final int mixedPort;
}

class AndroidVpnState {
  const AndroidVpnState({
    required this.running,
    required this.started,
    required this.vpnActive,
    this.error,
    this.controller,
  });

  final bool running;
  final bool started;
  final bool vpnActive;
  final String? error;
  final String? controller;
}

class AndroidVpnBridge {
  static const MethodChannel _channel = MethodChannel('com.clashx/native');

  static Future<bool> prepareVpn() async {
    final result = await _channel.invokeMethod<bool>('prepareVpn');
    return result ?? false;
  }

  static Future<void> _command(String method, Map<String, Object> args) async {
    try {
      final completed = await _channel
          .invokeMethod<bool>(method, args)
          .timeout(
            const Duration(seconds: 25),
            onTimeout: () => throw CoreException('内核服务操作超时'),
          );
      if (completed != true) throw CoreException('内核服务未确认操作成功');
    } on PlatformException catch (error) {
      throw CoreException(error.message ?? error.code);
    }
  }

  static Future<({AndroidConnection? connection, bool? requested})>
  connection() async {
    final map = await _channel
        .invokeMapMethod<String, dynamic>('getCoreConnection')
        .timeout(const Duration(seconds: 25));
    if (map == null || map['requested'] != null && map['requested'] is! bool) {
      throw CoreException('无法确认 Android 内核会话');
    }
    final requested = map['requested'] as bool?;
    if (map case {'controller': null, 'secret': null, 'mixedPort': null}) {
      return (connection: null, requested: requested);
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
        requested: requested,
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

  static Future<void> startCore({
    required int mixedPort,
    required String controller,
    required String secret,
  }) => _command('startCore', {
    'mixedPort': mixedPort,
    'controller': controller,
    'secret': secret,
  });

  static Future<void> setVpnEnabled(
    bool enabled, {
    required String controller,
    required String perAppMode,
    required List<String> packages,
  }) => _command('setVpnEnabled', {
    'controller': controller,
    'enabled': enabled,
    'perAppMode': perAppMode,
    'packages': packages,
  });

  static Future<void> stopVpn(String controller) =>
      _command('stopVpn', {'controller': controller});

  static Future<AndroidVpnState> getState() async {
    final map = await _channel.invokeMapMethod<String, dynamic>('getVpnState');
    if (map
        case {
          'running': bool running,
          'started': bool started,
          'vpnActive': bool vpnActive,
        }
        when (!started || running) &&
            (!vpnActive || started) &&
            (map['error'] == null || map['error'] is String) &&
            (!started || map['controller'] is String)) {
      return AndroidVpnState(
        running: running,
        started: started,
        vpnActive: vpnActive,
        error: map['error'] as String?,
        controller: started ? map['controller'] as String : null,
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
