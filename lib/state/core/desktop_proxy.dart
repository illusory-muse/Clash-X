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
    required int Function() activePort,
    SystemProxyWriter write = PlatformAdapter.setSystemProxy,
  }) : _activePort = activePort,
       _write = write,
       _checkJournal = write == PlatformAdapter.setSystemProxy;

  final AppSettings Function() _readSettings;
  final int Function() _activePort;
  final SystemProxyWriter _write;
  AppSettings get _settings => _readSettings();
  Future<void>? _applying;
  bool _osProxyDirty = false;
  // Only the native writer can recover a previous process's takeover. Its
  // restore operation does not even read OS settings without a journal.
  bool _checkJournal;

  bool get mayBeActive => _osProxyDirty;

  Future<void> _apply(bool enable, {bool fast = false}) async {
    if (!enable && !_osProxyDirty && !_checkJournal) return;
    _checkJournal = false;
    _osProxyDirty = true;
    final operation = _write(
      enable: enable,
      host: '127.0.0.1',
      // Restore is keyed by the ownership journal, even after the session died.
      port: enable ? _activePort() : 0,
      fast: fast,
    );
    _applying = operation;
    try {
      await operation;
      if (!enable) _osProxyDirty = false;
    } finally {
      if (identical(_applying, operation)) _applying = null;
    }
  }

  Future<void> _enable() async {
    try {
      await _apply(true);
    } catch (_) {
      try {
        await _apply(false);
      } catch (_) {
        // Keep the dirty flag set so shutdown retries a partial rollback.
      }
      rethrow;
    }
  }

  Future<void> restoreAfterStart() async {
    if (!_settings.proxyEnabled || !_settings.systemProxyEnabled) {
      await _apply(false);
      return;
    }
    try {
      await _enable();
    } catch (error) {
      _settings.systemProxyEnabled = false;
      _settings.proxyEnabled = _settings.tunEnabled;
      throw CoreException('系统代理开启失败：$error');
    }
  }

  Future<void> disableForStop() async {
    await _apply(false);
    _settings
      ..systemProxyEnabled = false
      ..tunEnabled = false
      ..proxyEnabled = false;
  }

  /// Suspend forwarding to a dead port without cancelling automatic recovery.
  Future<void> suspendForRecovery() => restoreOnExit(fast: false);

  /// Exit restores the OS without forgetting the next startup preference.
  Future<void> restoreOnExit({required bool fast}) async {
    final pending = _applying;
    // Never wait for a pending WinINet broadcast before issuing the final
    // disable; a failed earlier enable still gets cleaned because of the flag.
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
    if (enabled) {
      await _enable();
    } else {
      await _apply(false);
    }
    _settings.systemProxyEnabled = enabled;
    _settings.resumeSystemProxyEnabled = enabled;
    _settings.proxyEnabled = enabled || _settings.tunEnabled;
  }

  Future<void> setTun(bool enabled) async {
    // The old listener is about to disappear. Restore first, before any
    // preference mutation, so a rejected restore cannot advertise a new TUN.
    await suspendForRecovery();
    _settings.tunEnabled = enabled;
    _settings.resumeTunEnabled = enabled;
    _settings.proxyEnabled = enabled || _settings.systemProxyEnabled;
  }

  Future<void> setMaster(bool enabled, {required bool running}) async {
    final s = _settings;
    final tun = enabled && s.resumeTunEnabled;
    final system = enabled && (s.resumeSystemProxyEnabled || !tun);
    // A TUN restart applies the system proxy after the new port is ready.
    if (!system || tun != s.tunEnabled) {
      await _apply(false);
    } else if (!s.systemProxyEnabled && !tun && running) {
      await _enable();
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
  Duration get coreTimeout => fast
      ? const Duration(milliseconds: 900)
      : Duration(seconds: _mac ? 22 : 3);
}
