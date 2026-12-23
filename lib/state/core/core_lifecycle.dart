import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/runtime_config.dart'
    show defaultMixedPort, runtimeBindHost;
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
  waitingForRetry,
  running,
  reconfiguring,
  stopping,
  cleanupPending,
  closing,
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
       _launcher = launcher {
    _desktop = DesktopProxy(
      () => settings.value,
      activePort: () => mixedPort!,
      write: writeProxy,
    );
  }

  final CoreTarget target;
  final ValueChanged<ProfileCatalog> onWebProfiles;
  final ValueChanged<String>? onDiagnostic;
  final SettingsStore _store;
  final Profile? Function() _profile;
  final VoidCallback _onChanged;
  final void Function(String message) _onError;
  final CoreLauncher _launcher;
  late final DesktopProxy _desktop;
  final _supervisor = CoreSupervisor();
  final _operations = CoreOperationQueue();
  late final _recovery = RecoveryPolicy(target);
  Future<void>? _shutdown;
  Completer<void>? _profileChange;
  CoreSession? _session;
  CoreStatus? _status;
  CorePhase _phase = CorePhase.idle;
  String? _error;
  CorePhase get phase => _phase;
  bool get closed => phase == CorePhase.closed;
  bool get _exiting => phase == CorePhase.closing || closed;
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
  bool get webPaused => _recovery.webPaused;
  bool get reconnecting => _recovery.hasWebSession && !running && !_exiting;
  String get version => _status?.version ?? '';
  int? get mixedPort => running ? _status!.mixedPort : null;
  int? get pid => _session?.pid;
  MihomoApi? get api => running ? _session!.api : null;
  AppSettings get _settings => _store.value;

  Future<void> _serialize(Future<void> Function() action) {
    if (_exiting) return Future.value();
    final epoch = _operations.epoch;
    return _operations.run(() async {
      if (!_exiting &&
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
      if (!_exiting) _onError('保存设置失败：${errorText(error)}');
    }
  }

  void _transition(CorePhase phase) {
    _phase = phase;
    _onChanged();
  }

  Future<void> start() {
    if (_exiting) return Future.value();
    _operations.requestStart();
    return _operations.start(_operations.epoch, () async {
      if (running) return;
      _recovery.requestStart();
      await _start();
    });
  }

  void _scheduleRecovery() {
    final epoch = _operations.epoch;
    if (!_operations.accepts(epoch) || !_recovery.canRetry) return;
    _supervisor.retry(() => _retry(epoch));
  }

  void _retry(int epoch) {
    final generation = _supervisor.generation;
    unawaited(
      _operations.start(epoch, () async {
        if (generation == _supervisor.generation && _recovery.canRetry) {
          await _start();
        }
      }),
    );
  }

  void _cancelRecovery() {
    _operations.requestStop();
    _recovery.stop();
    _supervisor.cancel();
  }

  void authenticationExpired() {
    final session = _session;
    if (_exiting || session == null || needsLogin) return;
    _recovery.expireLogin();
    _onChanged();
    if (running) _reportLoss(session, ApiException('登录已过期', statusCode: 401));
  }

  void setForeground(bool foreground) {
    _recovery.setForeground(foreground);
    if (_exiting) return;
    if (target == CoreTarget.web) {
      if (!foreground) {
        // Retire the in-flight probe and its failure count as well as the timer.
        _supervisor.cancel();
      } else if (phase == CorePhase.waitingForRetry) {
        _retry(_operations.epoch);
      } else if (phase == CorePhase.running && !needsLogin) {
        _watch();
        _supervisor.probe();
      }
      return;
    }
    if (!foreground) return;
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

  Completer<void>? _exitCheck;

  /// An explicit quit may still be vetoed by the editor while settings drain.
  /// Delay launches, not health checks or shutdown, until that decision is final.
  Future<bool> holdStartsDuringExit(Future<bool> Function() cleanup) async {
    final check = _exitCheck = Completer<void>();
    try {
      return await cleanup();
    } finally {
      _exitCheck = null;
      check.complete();
    }
  }

  Future<void> _start({bool enableVpn = false}) async {
    final epoch = _operations.epoch;
    if (_exitCheck case final check?) await check.future;
    if (running || _exiting || !_operations.accepts(epoch)) return;
    _supervisor.cancel();
    _error = null;
    if (webPaused) {
      _transition(CorePhase.waitingForRetry);
      return;
    }
    try {
      if (_session != null) await _closeSession();
      if (_exiting || !_operations.accepts(epoch)) return;
      _transition(CorePhase.starting);
      await _openWithFallback(epoch);
    } catch (error) {
      if (_exiting) return;
      if (target == CoreTarget.desktop) await _suspendProxy();
      if (target == CoreTarget.android && error is CoreStopped) {
        _recovery.lostService();
      }
      if (!_exiting && _operations.accepts(epoch)) _failed(error, launch: true);
      return;
    }
    if (_exiting || !_operations.accepts(epoch)) return;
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
        if (_exiting) return;
        await _savePreference();
        if (!_exiting) _onError(errorText(error));
      }
    }
    if (!_exiting && _operations.accepts(epoch)) _ready();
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
      if (!_operations.accepts(epoch) || _exiting) return;
      await _savePreference();
      if (!_exiting && _operations.accepts(epoch)) {
        _onError('${errorText(error)}，已以普通模式启动（未启用 TUN）');
      }
    }
  }

  Future<void> _open(bool elevated, int epoch) async {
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
      final port = status.mixedPort;
      if (port != null &&
          !(session is AndroidCoreSession && session.attached)) {
        final configured = session.configuredMixedPort;
        if (port != (configured ?? defaultMixedPort)) {
          _onError(
            configured == null
                ? '本地端口 $defaultMixedPort 已被占用，已自动改用 $port'
                : '配置中的端口 $configured 不可用，已自动改用 $port',
          );
        }
      }
      _status = status;
    } catch (error) {
      if (!_exiting) {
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

  void _watch() {
    final session = _session!;
    _supervisor.watch(
      session,
      onLost: (error) =>
          _reportLoss(session, error, watch: _supervisor.generation),
      diagnostic: onDiagnostic,
      onHealthy: (status) {
        if (status.vpnActive == vpnActive &&
            status.version == version &&
            status.mixedPort == mixedPort) {
          return;
        }
        final vpnChanged = status.vpnActive != vpnActive;
        _status = status;
        if (vpnChanged && target == CoreTarget.android) {
          unawaited(_syncVpnPreference());
        }
        _onChanged();
      },
    );
  }

  void _ready({bool reconcileRules = false}) {
    if (!webPaused) _watch();
    _transition(CorePhase.running);
    final session = _session;
    if (reconcileRules &&
        session is AndroidCoreSession &&
        vpnActive &&
        !session.rulesCurrent) {
      unawaited(refreshPerAppRules());
    }
  }

  void _reportLoss(CoreSession source, Object error, {int? watch}) {
    final detected = _recovery.now();
    unawaited(
      _serialize(() async {
        if (!identical(_session, source) || !running) return;
        if (watch != null && watch != _supervisor.generation) return;
        await _disconnect(error, detected: detected);
      }),
    );
  }

  Future<void> _disconnect(Object error, {DateTime? detected}) async {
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
      if (!_exiting) _failed(stopError);
      return;
    }
    if (!_exiting) _failed(error, detected: detected);
  }

  Future<void> _suspendProxy() async {
    try {
      await _desktop.suspendForRecovery();
    } catch (error) {
      if (!_exiting) _onError('还原系统代理失败：${errorText(error)}');
    }
  }

  void _failed(Object error, {bool launch = false, DateTime? detected}) {
    final action = _recovery.failure(
      error,
      launch: launch,
      detected: detected,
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
          _transition(CorePhase.waitingForRetry);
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
    if (_exiting) return;
    _supervisor.cancel();
    _status = null;
    final session = _session;
    if (session == null) return;
    _transition(CorePhase.stopping);
    await session.close();
    if (identical(_session, session)) _session = null;
  }

  Future<void> stop() {
    if (_exiting) return Future.value();
    _cancelRecovery();
    return _operations.run(() async {
      if (!_exiting) await _stop();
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
        if (_exiting) return;
        _error = errorText(error);
        _onError(_error!);
        if (running && _session != null) {
          _operations.requestStart();
          _ready();
        } else {
          _transition(
            _session == null ? CorePhase.idle : CorePhase.cleanupPending,
          );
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
      if (!_exiting) _onError(_error!);
    } finally {
      if (!_exiting) {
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

  WebCoreSession? get _writableWebSession {
    final session = _session;
    if (session is! WebCoreSession ||
        !running ||
        webPaused ||
        needsLogin ||
        _exiting) {
      return null;
    }
    return session;
  }

  Future<T> editWebRuntime<T>(Future<T> Function(MihomoApi api) update) {
    // An offline command must not wait behind a handshake and run on success.
    final session = _writableWebSession;
    if (session == null) return Future.error(CoreStopped('服务未连接，设置未保存'));
    return _operations.run(() async {
      if (!identical(_writableWebSession, session)) {
        throw CoreStopped('服务已断开，设置未保存');
      }
      _supervisor.cancel();
      _transition(CorePhase.reconfiguring);
      try {
        return await update(session.api);
      } finally {
        if (!_exiting &&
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
      if (_exiting) return;
      await _savePreference();
      if (_exiting) return;
      final restart = wasTun != _settings.tunEnabled;
      if (restart || (!running && _settings.proxyEnabled)) {
        // A user starting a stopped core here also gets a fresh exit budget.
        if (!running) _recovery.requestStart();
        if (restart) await _closeSession();
        await _start();
      }
    } catch (error) {
      if (_exiting) return;
      if (_phase == CorePhase.stopping) {
        _failed(error);
      } else {
        _onError(errorText(error));
      }
    } finally {
      if (!_exiting && busy) {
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
      if (_exiting) {
        _settings.proxyEnabled = status.vpnActive;
        await _savePreference();
        return;
      }
      _status = status;
      await _syncVpnPreference();
    } catch (error) {
      if (_exiting) return;
      await _recoverAndroid(session, error);
      if (!_exiting && running) _onError(errorText(error));
      return;
    }
    if (!_exiting) _ready(reconcileRules: enabled);
  }

  Future<void> _recoverAndroid(AndroidCoreSession session, Object error) async {
    if (error is AndroidSessionSuperseded) return _disconnect(error);
    try {
      final status = await session.waitForRecovery();
      if (_exiting) return;
      _status = status;
      await _syncVpnPreference();
    } catch (recovery) {
      if (_exiting) return;
      await _disconnect(
        recovery is AndroidSessionSuperseded ? recovery : error,
      );
      return;
    }
    if (!_exiting) _ready();
  }

  Future<void> applyProfile(Profile? active, ProfileTransaction transaction) {
    final epoch = _operations.epoch;
    if (_exiting) return Future.error(CoreStopped('内核正在关闭，配置未保存'));
    return _operations.run(() async {
      if (_exiting ||
          phase == CorePhase.cleanupPending ||
          epoch != _operations.epoch) {
        throw CoreStopped('内核正在关闭，配置未保存');
      }
      if (target == CoreTarget.desktop &&
          _settings.systemProxyEnabled &&
          !_allowsSystemProxy(active)) {
        throw CoreException(_unreachableProxy);
      }
      if (target == CoreTarget.web) {
        throw StateError('Web configuration belongs to the server');
      }
      if (target == CoreTarget.android && !running) {
        await transaction.repairAndroidCatalog();
        return;
      }
      final session = running ? _session! as LocalCoreSession : null;
      _profileChange = Completer<void>();
      try {
        if (session != null) {
          _supervisor.cancel();
          _transition(CorePhase.reconfiguring);
        }
        await transaction.run(session, active);
      } catch (error) {
        if (!_exiting && session is AndroidCoreSession) {
          await _recoverAndroid(session, error);
        }
        rethrow;
      } finally {
        _profileChange!.complete();
        _profileChange = null;
        if (!_exiting && phase == CorePhase.reconfiguring) {
          _ready(reconcileRules: true);
        }
      }
    });
  }

  Future<void> setMode(String mode) => _serialize(() async {
    try {
      if (running) await (_session! as LocalCoreSession).setMode(mode);
    } catch (error) {
      if (!_exiting && error is AndroidSessionSuperseded) {
        await _disconnect(error);
      }
      if (!_exiting) _onError(errorText(error));
      return;
    }
    if (_exiting) return;
    _settings.mode = mode;
    _onChanged();
    await _savePreference();
  });

  void dispose() {
    if (_exiting) return;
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
      await _profileChange?.future;
      await _desktop.restoreOnExit(fast: false);
      await session?.close();
    } catch (error) {
      debugPrint('Desktop cleanup failed: $error');
    }
  }

  Future<void> shutdown({bool fast = false}) {
    final pending = _shutdown;
    if (pending != null) return pending;
    if (closed) return Future.value();
    // A desktop profile commit can still require a PUT to restore the last
    // snapshot. Veto quit rather than cutting it off or waiting on a hung disk.
    if (_profileChange != null) {
      return Future.error(CoreException('正在应用或还原配置，请稍后再退出'));
    }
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
    _phase = CorePhase.closing;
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
    _phase = CorePhase.closed;
  }
}
