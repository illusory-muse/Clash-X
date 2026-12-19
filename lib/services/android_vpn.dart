import 'package:flutter/services.dart';

import '../models/models.dart';

class AndroidVpnState {
  AndroidVpnState({
    required this.running,
    required this.started,
    required this.fd,
    this.vpnActive = false,
    this.error,
    this.generation = 0,
  });

  final bool running;
  final bool started;
  final int fd;
  final bool vpnActive;
  final String? error;
  final int generation;
}

class AndroidVpnBridge {
  static const MethodChannel _channel = MethodChannel('com.clashx/native');

  static Future<bool> prepareVpn() async {
    final result = await _channel.invokeMethod<bool>('prepareVpn');
    return result ?? false;
  }

  static Future<void> startCore({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
    required String perAppMode,
    required List<String> packages,
  }) async {
    await _channel.invokeMethod('startCore', {
      'homeDir': homeDir,
      'configPath': configPath,
      'controller': controller,
      'secret': secret,
      'perAppMode': perAppMode,
      'packages': packages,
    });
  }

  static Future<void> setVpnEnabled(
    bool enabled, {
    String? perAppMode,
    List<String>? packages,
  }) async {
    await _channel.invokeMethod('setVpnEnabled', {
      'enabled': enabled,
      if (perAppMode != null) 'perAppMode': perAppMode,
      if (packages != null) 'packages': packages,
    });
  }

  /// Kept for compatibility; stops the foreground core service completely.
  static Future<void> stopVpn() async {
    await _channel.invokeMethod('stopVpn');
  }

  static Future<AndroidVpnState> getState() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('getVpnState');
      if (map == null) {
        return AndroidVpnState(running: false, started: false, fd: 0);
      }
      return AndroidVpnState(
        running: map['running'] == true,
        started: map['started'] == true,
        fd: (map['fd'] as num?)?.toInt() ?? 0,
        vpnActive: map['vpnActive'] == true,
        error: map['error'] as String?,
        generation: (map['generation'] as num?)?.toInt() ?? 0,
      );
    } on MissingPluginException {
      return AndroidVpnState(running: false, started: false, fd: 0);
    }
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
