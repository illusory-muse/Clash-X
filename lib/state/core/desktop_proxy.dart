import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/platform_adapter.dart';

typedef SystemProxyWriter =
    Future<void> Function({
      required bool enable,
      required String host,
      required int port,
      bool fast,
    });

class DesktopProxy {
  DesktopProxy(
    this._readSettings, {
    SystemProxyWriter write = PlatformAdapter.setSystemProxy,
  }) : _write = write;

  final AppSettings Function() _readSettings;
  final SystemProxyWriter _write;
  AppSettings get _settings => _readSettings();
  Future<void>? _applying;

  Future<void> _apply(bool enable, {bool fast = false}) async {
    final operation = _write(
      enable: enable,
      host: '127.0.0.1',
      port: _settings.mixedPort,
      fast: fast,
    );
    _applying = operation;
    try {
      await operation;
    } finally {
      _applying = null;
    }
  }

  Future<void> restoreAfterStart() async {
    if (!_settings.proxyEnabled || !_settings.systemProxyEnabled) return;
    try {
      await _apply(true);
    } catch (error) {
      _settings.systemProxyEnabled = false;
      _settings.proxyEnabled = _settings.tunEnabled;
      throw CoreException('系统代理开启失败：$error');
    }
  }

  Future<void> disableForStop() async {
    await _apply(false);
    _settings.systemProxyEnabled = false;
    _settings.proxyEnabled = _settings.tunEnabled;
  }

  /// Exit restores the OS without forgetting the next startup preference.
  Future<void> restoreOnExit({required bool fast}) async {
    final pending = _applying;
    if (pending == null && !_settings.systemProxyEnabled) return;
    // On Windows registry writes are synchronous. Never wait for a pending
    // WinINet broadcast before issuing the final disable.
    if (pending != null && !fast) {
      try {
        await pending;
      } catch (_) {
        // A partially applied OS change also needs to be undone.
      }
    }
    await _apply(false, fast: fast);
  }

  Future<void> setSystemProxy(bool enabled) async {
    if (_settings.systemProxyEnabled == enabled) return;
    await _apply(enabled);
    _settings.systemProxyEnabled = enabled;
    _settings.resumeSystemProxyEnabled = enabled;
    _settings.proxyEnabled = enabled || _settings.tunEnabled;
  }

  Future<void> setTun(bool enabled) async {
    _settings.tunEnabled = enabled;
    _settings.resumeTunEnabled = enabled;
    _settings.proxyEnabled = enabled || _settings.systemProxyEnabled;
  }

  Future<void> setMaster(bool enabled, {required bool running}) async {
    final s = _settings;
    final tun = enabled && s.resumeTunEnabled;
    final system = enabled && (s.resumeSystemProxyEnabled || !tun);
    // A TUN restart applies the system proxy after the new port is ready.
    if (s.systemProxyEnabled && !system) {
      await _apply(false);
    } else if (system && !s.systemProxyEnabled && !tun && running) {
      await _apply(true);
    }
    if (!enabled) {
      s.resumeTunEnabled = s.tunEnabled;
      s.resumeSystemProxyEnabled = s.systemProxyEnabled;
    }
    s.proxyEnabled = enabled;
    s.tunEnabled = tun;
    s.systemProxyEnabled = system;
  }
}

class ShutdownPolicy {
  ShutdownPolicy({required bool fast, required TargetPlatform platform})
    : fast = fast && platform == TargetPlatform.windows,
      _mac = platform == TargetPlatform.macOS;

  final bool fast;
  final bool _mac;

  Duration get proxyTimeout => fast
      ? const Duration(milliseconds: 900)
      : Duration(seconds: _mac ? 20 : 4);
  Duration get coreTimeout =>
      fast ? const Duration(milliseconds: 900) : const Duration(seconds: 3);
  Duration get totalTimeout => fast
      ? const Duration(milliseconds: 1100)
      : Duration(seconds: _mac ? 24 : 6);
}
