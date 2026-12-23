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

/// Only a completed platform write proves takeover. A failed or interrupted
/// write still needs a journal check before its listener can be released.
enum ProxyLease { released, active, uncertain }

class DesktopProxy {
  DesktopProxy(
    this._readSettings, {
    required int Function() activePort,
    this.onLeaseChanged,
    SystemProxyWriter write = PlatformAdapter.setSystemProxy,
  }) : _activePort = activePort,
       _write = write,
       _checkJournal = write == PlatformAdapter.setSystemProxy;

  final AppSettings Function() _readSettings;
  final int Function() _activePort;
  final VoidCallback? onLeaseChanged;
  final SystemProxyWriter _write;
  AppSettings get _settings => _readSettings();
  Future<void>? _applying;
  ProxyLease _lease = ProxyLease.released;
  ProxyLease get lease => _lease;
  // Only the native writer can recover a previous process's takeover. Its
  // restore operation does not even read OS settings without a journal.
  bool _checkJournal;

  bool get mayBeActive => _lease != ProxyLease.released;

  /// Called by the primary instance before loading any user data.
  Future<void> recoverPrevious() async {
    _checkJournal = true;
    await _apply(false);
  }

  Future<void> _apply(bool enable, {bool fast = false}) async {
    if (!enable && !mayBeActive && !_checkJournal) return;
    _checkJournal = false;
    _lease = ProxyLease.uncertain;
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
      // A fast exit can supersede an outstanding change notification.
      if (identical(_applying, operation)) {
        _lease = enable ? ProxyLease.active : ProxyLease.released;
        onLeaseChanged?.call();
      }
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
        // Keep the lease uncertain so shutdown retries a partial rollback.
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
    // disable; a failed earlier enable still gets cleaned through its lease.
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
    if (_settings.systemProxyEnabled == enabled &&
        _lease == (enabled ? ProxyLease.active : ProxyLease.released)) {
      return;
    }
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
    } else if (_lease != ProxyLease.active && running) {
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
