import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/runtime_config.dart' show runtimeBindHost;
import '../../models/models.dart';
import '../../models/profile_catalog.dart';
import '../../services/mihomo_api.dart';
import '../../services/platform_adapter.dart';
import '../../utils/format.dart';
import '../features/settings_store.dart';
import 'operation_queue.dart';
import 'recovery_policy.dart';
import 'profile_transaction.dart';
import 'android_core_session.dart';
import 'core_launcher.dart';
import 'core_session.dart';
import 'core_supervisor.dart';
import 'desktop_proxy.dart';

enum CorePhase {
  idle,
  starting,
  running,
  reconfiguring,
  stopping,
  cleanupPending,
  closed,
}

/// Single owner of native sessions. All normal lifecycle changes run in order;
/// shutdown immediately invalidates outstanding work, including startup.
class CoreLifecycle {
  CoreLifecycle({
    required this.target,
    required SettingsStore settings,
    required Profile? Function() profile,
    required VoidCallback onChanged,
    required void Function(String message) onError,
    required this.onWebProfiles,
    this.onDiagnostic,
    CoreLauncher launcher = const CoreLauncher(),
    SystemProxyWriter writeProxy = PlatformAdapter.setSystemProxy,
  }) : _store = settings,
       _profile = profile,
       _onChanged = onChanged,
       _onError = onError,
       _launcher = launcher,
       _desktop = DesktopProxy(() => settings.value, write: writeProxy);

  final CoreTarget target;
  final ValueChanged<ProfileCatalog> onWebProfiles;
  final ValueChanged<String>? onDiagnostic;
  final SettingsStore _store;
  final Profile? Function() _profile;
  final VoidCallback _onChanged;
  final void Function(String message) _onError;
  final CoreLauncher _launcher;
  final DesktopProxy _desktop;
  final _supervisor = CoreSupervisor();
  final _operations = CoreOperationQueue();
  late final _recovery = RecoveryPolicy(target);
  Future<void>? _shutdown;
  CoreSession? _session;
  CoreStatus? _status;
  CorePhase _phase = CorePhase.idle;
  String? _error;
  CorePhase get phase => _phase;
  bool get closed => phase == CorePhase.closed;
  bool get running => _status != null && !closed;
  bool get busy =>
      phase != CorePhase.idle &&
      phase != CorePhase.running &&
      phase != CorePhase.cleanupPending;
  bool get vpnActive => running && _status!.vpnActive;
  bool get systemProxyMayBeActive =>
      target == CoreTarget.desktop && _desktop.mayBeActive;
  String? get error => _error;
  bool get needsLogin => _recovery.needsLogin;
  bool get reconnecting =>
      target == CoreTarget.web &&
      !needsLogin &&
      (phase == CorePhase.stopping || phase == CorePhase.starting);
  String get version => _status?.version ?? '';
  int? get pid => _session?.pid;
  MihomoApi? get api => running ? _session!.api : null;
  AppSettings get _settings => _store.value;

  Future<void> _serialize(Future<void> Function() action) {
    final epoch = _operations.epoch;
    return _operations.run(() async {
      if (!closed &&
          epoch == _operations.epoch &&
          phase != CorePhase.cleanupPending) {
        await action();
      }
    });
  }

  Future<void> _savePreference() async {
    try {
      await _store.save();
    } catch (error) {
      if (!closed) _onError('保存设置失败：${errorText(error)}');
    }
  }

  void _transition(CorePhase phase) {
    _phase = phase;
    _onChanged();
  }

  Future<void> start() {
    if (closed) return Future.value();
    _operations.requestStart();
    return _operations.start(_operations.epoch, () async {
      if (running) return;
      _recovery.requestStart();
      await _start();
    });
  }

  void _scheduleRecovery() {
    final epoch = _operations.epoch;
    if (!_operations.accepts(epoch)) return;
    _supervisor.retry(() {
      unawaited(
        _operations.start(epoch, () async {
          if (_recovery.canRetry) await _start();
        }),
      );
    });
  }

  void _cancelRecovery() {
    _operations.requestStop();
    _recovery.stop();
    _supervisor.cancel();
  }

  void authenticationExpired() {
    final session = _session;
    if (closed || session == null || needsLogin) return;
    _recovery.expireLogin();
    _onChanged();
    if (running) _reportLoss(session, ApiException('登录已过期', statusCode: 401));
  }

  void setForeground(bool foreground) {
    _recovery.setForeground(foreground);
    if (!foreground || closed) return;
    if (_recovery.waitingForService) {
      unawaited(
        _operations.start(_operations.epoch, () async {
          if (_recovery.waitingForService) await _start();
        }),
      );
    } else if (running) {
      _supervisor.probe();
    }
  }

  Future<void> _start({bool enableVpn = false}) async {
    if (running || closed) return;
    final epoch = _operations.epoch;
    _supervisor.cancel();
    _error = null;
    try {
      if (_session != null) await _closeSession();
      if (closed || !_operations.accepts(epoch)) return;
      _transition(CorePhase.starting);
      await _openWithFallback(epoch);
    } catch (error) {
      if (closed) return;
      if (target == CoreTarget.desktop) await _suspendProxy();
      if (target == CoreTarget.android && error is CoreStopped) {
        _recovery.lostService();
      }
      if (!closed && _operations.accepts(epoch)) _failed(error, launch: true);
      return;
    }
    if (closed || !_operations.accepts(epoch)) return;
    _recovery.connected();
    if (target == CoreTarget.android) {
      final android = _session! as AndroidCoreSession;
      if (android.startupWarning case final warning?) _onError(warning);
      if (!vpnActive && enableVpn) {
        await _switchVpn(true);
        return;
      }
      await _syncVpnPreference();
    }
    if (target == CoreTarget.desktop) {
      try {
        if (_settings.systemProxyEnabled && !_allowsSystemProxy(_profile())) {
          await _desktop.suspendForRecovery();
          _settings.systemProxyEnabled = false;
          _settings.proxyEnabled = _settings.tunEnabled;
          throw CoreException(_unreachableProxy);
        }
        await _desktop.restoreAfterStart();
      } catch (error) {
        if (closed) return;
        await _savePreference();
        if (!closed) _onError(errorText(error));
      }
    }
    if (!closed && _operations.accepts(epoch)) _ready();
  }

  Future<void> _openWithFallback(int epoch) async {
    final elevated =
        target == CoreTarget.desktop &&
        _settings.proxyEnabled &&
        _settings.tunEnabled;
    try {
      await _open(elevated, epoch);
    } catch (error) {
      if (!elevated ||
          !_operations.accepts(epoch) ||
          _session != null ||
          error is FormatException) {
        rethrow;
      }
      _settings.tunEnabled = false;
      _settings.proxyEnabled = _settings.systemProxyEnabled;
      try {
        await _open(false, epoch);
      } catch (_) {
        // Both launches failed: there is no evidence that TUN was the cause.
        _settings.tunEnabled = true;
        _settings.proxyEnabled = true;
        rethrow;
      }
      if (closed) return;
      await _savePreference();
      if (!closed) _onError('${errorText(error)}，已以普通模式启动（未启用 TUN）');
    }
  }

  Future<void> _open(bool elevated, int epoch) async {
    final preferred = _settings.mixedPort;
    final session = await _launcher.prepare(
      target: target,
      settings: _settings,
      profile: _profile(),
      elevated: elevated,
    );
    if (!_operations.accepts(epoch)) {
      session.detach();
      return;
    }
    _session = session;
    if (target == CoreTarget.web) {
      session.api.onUnauthorized = (error) {
        if (identical(session, _session)) authenticationExpired();
      };
    }
    try {
      final status = await session.start(() {
        _reportLoss(session, CoreStopped('内核意外退出，正在自动重启…'));
      });
      if (!_operations.accepts(epoch)) return;
      if (session is WebCoreSession) onWebProfiles(session.catalog);
      final port = session.mixedPort;
      if (port != null) {
        final configured = session.configuredMixedPort;
        final fallback = configured != null && port != configured;
        if (port != preferred) {
          _settings.mixedPort = port;
          await _savePreference();
          if (closed) return;
        }
        if (fallback) {
          _onError('配置中的端口 $configured 不可用，已自动改用 $port');
        } else if (configured == null &&
            port != preferred &&
            !(session is AndroidCoreSession && session.attached)) {
          _onError('本地端口 $preferred 已被占用，已自动改用 $port');
        }
      }
      _status = status;
    } catch (error) {
      if (!closed) {
        if (session is AndroidCoreSession) {
          if (session.attached || error is CoreStopped) _recovery.lostService();
          _detachAndroid();
        } else {
          await _closeSession();
        }
      }
      rethrow;
    }
  }

  void _detachAndroid() {
    _supervisor.cancel();
    _session!.detach();
    _session = null;
    _status = null;
    _transition(CorePhase.stopping);
  }

  Future<void> _syncVpnPreference() async {
    if (_settings.proxyEnabled == vpnActive) return;
    _settings.proxyEnabled = vpnActive;
    await _savePreference();
  }

  void _ready({bool reconcileRules = false}) {
    final session = _session!;
    _supervisor.watch(
      session,
      onLost: (error) =>
          _reportLoss(session, error, watch: _supervisor.generation),
      diagnostic: onDiagnostic,
      onHealthy: (status) {
        if (status.vpnActive == vpnActive && status.version == version) return;
        final vpnChanged = status.vpnActive != vpnActive;
        _status = status;
        if (vpnChanged && target == CoreTarget.android) {
          unawaited(_syncVpnPreference());
        }
        _onChanged();
      },
    );
    _transition(CorePhase.running);
    if (reconcileRules &&
        session is AndroidCoreSession &&
        vpnActive &&
        !session.rulesCurrent) {
      unawaited(refreshPerAppRules());
    }
  }

  void _reportLoss(CoreSession source, Object error, {int? watch}) {
    unawaited(
      _serialize(() async {
        if (!identical(_session, source) || !running) return;
        if (watch != null && watch != _supervisor.generation) return;
        await _disconnect(error);
      }),
    );
  }

  Future<void> _disconnect(Object error) async {
    if (target == CoreTarget.android) {
      _detachAndroid();
      _recovery.lostService();
      onDiagnostic?.call('Android 内核连接已断开，将重新检查原生服务');
      _failed(error);
      return;
    }
    if (target == CoreTarget.desktop) await _suspendProxy();
    try {
      await _closeSession();
    } catch (stopError) {
      if (!closed) _failed(stopError);
      return;
    }
    if (!closed) _failed(error);
  }

  Future<void> _suspendProxy() async {
    try {
      await _desktop.suspendForRecovery();
    } catch (error) {
      if (!closed) _onError('还原系统代理失败：${errorText(error)}');
    }
  }

  void _failed(Object error, {bool launch = false}) {
    final action = _recovery.failure(
      error,
      launch: launch,
      cleanupPending: _session != null,
    );
    _error = _recovery.describe(error);
    switch (action) {
      case RecoveryAction.superseded:
      case RecoveryAction.login:
        _cancelRecovery();
      case RecoveryAction.retry:
        _scheduleRecovery();
        if (target == CoreTarget.web) {
          _transition(CorePhase.starting);
          return;
        }
        if (target == CoreTarget.desktop) onDiagnostic?.call(_error!);
      case RecoveryAction.manual:
        _onError(_error!);
      case RecoveryAction.waitForForeground:
        break;
    }
    _transition(_session == null ? CorePhase.idle : CorePhase.cleanupPending);
  }

  Future<void> _closeSession() async {
    if (closed) return;
    _supervisor.cancel();
    _status = null;
    final session = _session;
    if (session == null) return;
    _transition(CorePhase.stopping);
    await session.close();
    if (identical(_session, session)) _session = null;
  }

  Future<void> stop() {
    _cancelRecovery();
    return _operations.run(() async {
      if (!closed) await _stop();
    });
  }

  Future<void> _stop() async {
    _supervisor.cancel();
    _transition(CorePhase.stopping);
    if (target == CoreTarget.desktop) {
      try {
        await _desktop.disableForStop();
        await _savePreference();
      } catch (error) {
        if (closed) return;
        _error = errorText(error);
        _onError(_error!);
        if (running && _session != null) {
          _operations.requestStart();
          _ready();
        } else {
          _transition(CorePhase.idle);
        }
        return;
      }
    } else if (target == CoreTarget.android) {
      _settings.proxyEnabled = false;
      await _savePreference();
    }
    try {
      await _closeSession();
      _error = null;
    } catch (error) {
      _error = errorText(error);
      if (!closed) _onError(_error!);
    } finally {
      if (!closed) {
        _transition(
          _session == null ? CorePhase.idle : CorePhase.cleanupPending,
        );
      }
    }
  }

  static const _unreachableProxy = '当前配置未监听 127.0.0.1，请先调整绑定地址或关闭系统代理';

  bool _allowsSystemProxy(Profile? profile) =>
      const {'127.0.0.1', '0.0.0.0'}.contains(runtimeBindHost(profile));

  Future<void> toggleMaster() => _serialize(() async {
    _operations.requestStart();
    switch (target) {
      case CoreTarget.android:
        if (running) {
          await _switchVpn(!vpnActive);
        } else {
          await _start(enableVpn: true);
        }
      case CoreTarget.desktop:
        if (!_settings.proxyEnabled &&
            (_settings.resumeSystemProxyEnabled ||
                !_settings.resumeTunEnabled) &&
            !_allowsSystemProxy(_profile())) {
          _onError(_unreachableProxy);
          return;
        }
        await _changeDesktop(
          () => _desktop.setMaster(!_settings.proxyEnabled, running: running),
        );
      case CoreTarget.web:
        return;
    }
  });

  Future<void> setSystemProxy(bool enabled) => _serialize(() async {
    if (target != CoreTarget.desktop) {
      _onError('当前环境不支持设置系统代理');
      return;
    }
    if (enabled && !running) {
      _onError('内核未运行，请先启动内核');
      return;
    }
    if (enabled && !_allowsSystemProxy(_profile())) {
      _onError(_unreachableProxy);
      return;
    }
    await _changeDesktop(() => _desktop.setSystemProxy(enabled));
  });

  Future<void> setTun(bool enabled) => _serialize(() async {
    if (target == CoreTarget.desktop && _settings.tunEnabled != enabled) {
      _operations.requestStart();
      await _changeDesktop(() => _desktop.setTun(enabled));
    }
  });

  Future<T> editWebRuntime<T>(Future<T> Function(MihomoApi api) update) {
    final session = _session;
    return _operations.run(() async {
      if (!running ||
          session is! WebCoreSession ||
          !identical(_session, session) ||
          needsLogin) {
        throw CoreStopped('服务未连接，设置未保存');
      }
      _supervisor.cancel();
      _transition(CorePhase.reconfiguring);
      try {
        return await update(session.api);
      } finally {
        if (!closed &&
            running &&
            phase == CorePhase.reconfiguring &&
            !needsLogin) {
          _ready();
        }
      }
    });
  }

  Future<void> _changeDesktop(Future<void> Function() update) async {
    final wasTun = _settings.tunEnabled;
    _transition(CorePhase.reconfiguring);
    try {
      await update();
      if (closed) return;
      await _savePreference();
      if (closed) return;
      if (wasTun != _settings.tunEnabled) {
        await _closeSession();
        await _start();
      } else if (!running && _settings.proxyEnabled) {
        await _start();
      }
    } catch (error) {
      if (closed) return;
      if (_phase == CorePhase.stopping) {
        _failed(error);
      } else {
        _onError(errorText(error));
      }
    } finally {
      if (!closed && busy) {
        _transition(running ? CorePhase.running : CorePhase.idle);
      }
    }
  }

  Future<void> refreshPerAppRules() => _serialize(() async {
    if (vpnActive && !(_session! as AndroidCoreSession).rulesCurrent) {
      await _switchVpn(true, refresh: true);
    }
  });

  Future<void> _switchVpn(bool enabled, {bool refresh = false}) async {
    final session = _session! as AndroidCoreSession;
    _supervisor.cancel();
    _transition(CorePhase.reconfiguring);
    try {
      final status = refresh
          ? await session.refreshRules()
          : await session.switchVpn(enabled);
      if (closed) {
        _settings.proxyEnabled = status.vpnActive;
        await _savePreference();
        return;
      }
      _status = status;
      await _syncVpnPreference();
    } catch (error) {
      if (closed) return;
      await _recoverAndroid(session, error);
      if (!closed && running) _onError(errorText(error));
      return;
    }
    if (!closed) _ready(reconcileRules: enabled);
  }

  Future<void> _recoverAndroid(AndroidCoreSession session, Object error) async {
    if (error is AndroidSessionSuperseded) return _disconnect(error);
    try {
      final status = await session.waitForRecovery();
      if (closed) return;
      _status = status;
      await _syncVpnPreference();
    } catch (recovery) {
      if (closed) return;
      await _disconnect(
        recovery is AndroidSessionSuperseded ? recovery : error,
      );
      return;
    }
    if (!closed) _ready();
  }

  Future<void> applyProfile(Profile? active, ProfileTransaction transaction) =>
      _operations.run(() async {
        if (target == CoreTarget.desktop &&
            _settings.systemProxyEnabled &&
            !_allowsSystemProxy(active)) {
          throw CoreException(_unreachableProxy);
        }
        if (target == CoreTarget.web) {
          throw StateError('Web configuration belongs to the server');
        }
        if (target == CoreTarget.android && !running) {
          throw CoreStopped('请先连接 Android 内核，再应用配置');
        }
        if (closed || phase == CorePhase.cleanupPending) {
          throw CoreStopped('内核正在关闭，配置未保存');
        }
        final session = running ? _session! as LocalCoreSession : null;
        if (session != null) {
          _supervisor.cancel();
          _transition(CorePhase.reconfiguring);
        }
        try {
          await transaction.run(session);
        } catch (error) {
          if (!closed && session is AndroidCoreSession) {
            await _recoverAndroid(session, error);
          }
          rethrow;
        } finally {
          if (!closed && phase == CorePhase.reconfiguring) {
            _ready(reconcileRules: true);
          }
        }
      });

  Future<void> setMode(String mode) => _serialize(() async {
    try {
      if (running) await (_session! as LocalCoreSession).setMode(mode);
    } catch (error) {
      if (!closed && error is AndroidSessionSuperseded) {
        await _disconnect(error);
      }
      if (!closed) _onError(errorText(error));
      return;
    }
    if (closed) return;
    _settings.mode = mode;
    _onChanged();
    await _savePreference();
  });

  void dispose() {
    if (closed) return;
    _cancelRecovery();
    final session = _session;
    _phase = CorePhase.closed;
    _session = null;
    _status = null;
    if (target == CoreTarget.desktop) {
      unawaited(_disposeDesktop(session));
    } else {
      // A destroyed Activity or browser may detach, never stop its host.
      session?.detach();
    }
  }

  Future<void> _disposeDesktop(CoreSession? session) async {
    try {
      await _desktop.restoreOnExit(fast: false);
      await session?.close();
    } catch (error) {
      debugPrint('Desktop cleanup failed: $error');
    }
  }

  Future<void> shutdown({bool fast = false}) {
    final pending = _shutdown;
    if (pending != null) return pending;
    final future = _shutdownNow(fast);
    _shutdown = future;
    future.then(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_shutdown, future)) _shutdown = null;
      },
    );
    return future;
  }

  Future<void> _shutdownNow(bool fast) async {
    _phase = CorePhase.closed;
    _cancelRecovery();
    final policy = ShutdownPolicy(fast: fast, platform: defaultTargetPlatform);
    final session = _session;
    if (target == CoreTarget.desktop) {
      try {
        // The proxy must be restored while the core is still reachable.
        await _desktop
            .restoreOnExit(fast: policy.fast)
            .timeout(policy.proxyTimeout);
      } catch (_) {
        _operations.requestStart();
        if (_status != null && session != null && !session.closed) {
          _ready();
        } else {
          _transition(
            session == null ? CorePhase.idle : CorePhase.cleanupPending,
          );
        }
        rethrow;
      }
    }
    try {
      await session?.close(fast: policy.fast).timeout(policy.coreTimeout);
    } catch (error) {
      _error = '内核退出未确认，请重试：${errorText(error)}';
      _status = null;
      _transition(CorePhase.cleanupPending);
      rethrow;
    }
    _session = null;
    _status = null;
  }
}
