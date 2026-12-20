import 'package:flutter/services.dart';

import '../models/models.dart';

class AndroidVpnState {
  const AndroidVpnState({
    required this.running,
    required this.started,
    required this.vpnActive,
    this.error,
  });

  final bool running;
  final bool started;
  final bool vpnActive;
  final String? error;
}

class AndroidVpnBridge {
  static const MethodChannel _channel = MethodChannel('com.clashx/native');

  static Future<bool> prepareVpn() async {
    final result = await _channel.invokeMethod<bool>('prepareVpn');
    return result ?? false;
  }

  static Future<void> _command(
    String method, [
    Map<String, Object>? args,
  ]) async {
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

  static Future<void> startCore({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
  }) => _command('startCore', {
    'homeDir': homeDir,
    'configPath': configPath,
    'controller': controller,
    'secret': secret,
  });

  static Future<void> setVpnEnabled(
    bool enabled, {
    required String perAppMode,
    required List<String> packages,
  }) => _command('setVpnEnabled', {
    'enabled': enabled,
    'perAppMode': perAppMode,
    'packages': packages,
  });

  static Future<void> stopVpn() => _command('stopVpn');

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
            (map['error'] == null || map['error'] is String)) {
      return AndroidVpnState(
        running: running,
        started: started,
        vpnActive: vpnActive,
        error: map['error'] as String?,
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
