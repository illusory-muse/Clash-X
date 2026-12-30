import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../client/control_client.dart';
import '../../client/runtime_snapshot.dart';
import '../../domain/runtime_config.dart'
    show defaultMixedPort, runtimeBindHost;
import '../../models/models.dart';
import '../../models/profile_catalog.dart';
import '../../services/key_value_store.dart' show ProfilePublicationUncertain;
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
    this.reloadProfiles,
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
      onLeaseChanged: () {
        // A timed-out exit can finish restoring the OS after the UI resumes.
        if (phase == CorePhase.running || cleanupPending) _onChanged();
      },
      write: writeProxy,
    );
  }

  final CoreTarget target;
  final ValueChanged<ProfileCatalog> onWebProfiles;
  final Future<void> Function()? reloadProfiles;
  bool _reloadRequired = false;
  bool get reloadRequired => _reloadRequired;
  final ValueChanged<String>? onDiagnostic;
  final SettingsStore _store;
  final Profile? Function() _profile;
  final VoidCallback _onChanged;
  final void Function(String message) _onError;
  final CoreLauncher _launcher;
  late final DesktopProxy _desktop;
  final _supervisor = CoreSupervisor();
  final operations = CoreOperationQueue();
  late final _recovery = RecoveryPolicy(target);
  Future<void>? _shutdown;
  Completer<void>? _profileChange;
  CoreSession? _session;
  CoreStatus? _status;
  CorePhase _phase = CorePhase.idle;
  String? _error;
  CoreFailureKind? _failureKind;
  bool _retryPending = false;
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
  bool get systemProxyActive =>
      target == CoreTarget.desktop &&
      running &&
      _desktop.lease == ProxyLease.active;
  bool get proxyRestoreRequired =>
      target == CoreTarget.desktop && _desktop.lease == ProxyLease.uncertain;
  bool get cleanupPending => phase == CorePhase.cleanupPending;

  // A stopped desktop can cancel a pending request to resume takeover.
  // While running, toggle only what the listener and the lease confirm.
  bool get desktopMasterRequested => running
      ? systemProxyActive || (localRouting?.tunEnabled ?? _settings.tunEnabled)
      : _settings.proxyEnabled;
  String? get error =>
      _error ??
      (_reloadRequired ? ProfilePublicationUncertain().message : null);
  CoreFailureKind? get failureKind =>
      _reloadRequired ? CoreFailureKind.publicationUncertain : _failureKind;
  bool get retryPending => _retryPending;
  bool get needsLogin => _recovery.needsLogin;
  bool get webPaused => _recovery.webPaused;
  bool get reconnecting => _recovery.hasWebSession && !running && !_exiting;
  String get version => _status?.version ?? '';
  int? get mixedPort => running ? _status!.mixedPort : null;
  int? get pid => _session?.pid;
  MihomoApi? get api => running ? _session!.api : null;
  AppSettings get _settings => _store.value;

  LocalCoreSession? get _local {
    final session = _session;
    return running && session is LocalCoreSession ? session : null;
  }

  RuntimeRouting? get localRouting => _local?.routing;

  Future<RuntimeSnapshot?> observeLocal() async {
    final session = _local;
    if (phase != CorePhase.running || session == null) return null;
    try {
      return await session.observe();
    } on RuntimeUncertain catch (error) {
      if (target == CoreTarget.desktop) _reportLoss(session, error);
      rethrow;
    }
  }

  Future<void> _serialize(Future<void> Function() action) {
    if (_exiting) return Future.value();
    final epoch = operations.epoch;
    return operations.run(() async {
      if (!_exiting &&
          epoch == operations.epoch &&
          !cleanupPending &&
          !_reloadRequired) {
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
    if (phase != CorePhase.running) _local?.invalidateObservation();
    _phase = phase;
    _onChanged();
  }

  Future<void> recoverDesktopProxy() async {
    if (target != CoreTarget.desktop || _exiting || _session != null) return;
    try {
      await _desktop.recoverPrevious();
    } catch (error) {
      throw CoreException('上次系统代理尚未还原，请检查系统设置后重试：${errorText(error)}');
    }
  }

  Future<void> start() {
    if (_exiting) return Future.value();
    operations.requestStart();
    return operations.start(operations.epoch, () async {
      if (running) return;
      _recovery.requestStart();
      await _start();
    });
  }

  void _scheduleRecovery() {
    final epoch = operations.epoch;
    if (!operations.accepts(epoch) || !_recovery.canRetry) return;
    _retryPending = true;
    _supervisor.retry(() => _retry(epoch));
  }

  void _retry(int epoch) {
    final generation = _supervisor.generation;
    unawaited(
      operations
          .start(epoch, () async {
            _retryPending = false;
            if (generation == _supervisor.generation && _recovery.canRetry) {
              await _start();
            }
          })
          .whenComplete(() {
            if (generation == _supervisor.generation) _retryPending = false;
          }),
    );
  }

  void _cancelRecovery() {
    _retryPending = false;
    operations.requestStop();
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
        _retryPending = false;
        _supervisor.cancel();
      } else if (phase == CorePhase.waitingForRetry) {
        _retry(operations.epoch);
      } else if (phase == CorePhase.running && !needsLogin) {
        _watch();
        _supervisor.probe();
      }
      return;
    }
    if (!foreground) {
      _local?.invalidateObservation();
      return;
    }
    if (_recovery.waitingForService) {
      unawaited(
        operations.start(operations.epoch, () async {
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
    final epoch = operations.epoch;
    _retryPending = false;
    if (_exitCheck case final check?) await check.future;
    if (running || _exiting || !operations.accepts(epoch)) return;
    _supervisor.cancel();
    _error = null;
    _failureKind = null;
    if (webPaused) {
      _transition(CorePhase.waitingForRetry);
      return;
    }
    try {
      if (_session != null) await _closeSession();
      if (_exiting || !operations.accepts(epoch)) return;
      _transition(CorePhase.starting);
      if (_reloadRequired) {
        // A failed publication may already be durable. Only a fresh disk read
        // can choose the profile for the next engine, even on manual retry.
        final reload = reloadProfiles;
        if (reload == null) throw ProfilePublicationUncertain();
        await reload();
        if (_exiting || !operations.accepts(epoch)) return;
        _reloadRequired = false;
      }
      await _openWithFallback(epoch);
    } catch (error) {
      if (_exiting) return;
      if (target == CoreTarget.android && error is CoreStopped) {
        _recovery.lostService();
      }
      if (!_exiting && operations.accepts(epoch)) _failed(error, launch: true);
      return;
    }
    if (_exiting || !operations.accepts(epoch)) return;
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
    if (!_exiting && operations.accepts(epoch)) _ready();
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
          !operations.accepts(epoch) ||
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
      if (!operations.accepts(epoch) || _exiting) return;
      await _savePreference();
      if (!_exiting && operations.accepts(epoch)) {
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
    if (!operations.accepts(epoch)) {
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
      if (!operations.accepts(epoch)) return;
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
    _retryPending = false;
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

  void _ready() {
    if (!webPaused) _watch();
    _transition(CorePhase.running);
  }

  // A health probe must not publish a state that can still be rolled back.
  void _beginRuntimeChange() {
    _supervisor.cancel();
    _transition(CorePhase.reconfiguring);
  }

  void _finishRuntimeChange() {
    // A disconnect, shutdown or completed recovery owns the next phase.
    if (phase != CorePhase.reconfiguring || !running || needsLogin) return;
    _ready();
  }

  void _reportLoss(CoreSession source, Object error, {int? watch}) {
    final detected = _recovery.now();
    unawaited(
      _serialize(() async {
        if (!identical(_session, source) || !running) return;
        if (watch != null && watch != _supervisor.generation) return;
        if (error is RuntimeUncertain) {
          operations.retireSession(operations.epoch);
        }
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
    try {
      await _closeSession();
    } catch (stopError) {
      if (!_exiting) _failed(stopError);
      return;
    }
    if (!_exiting) _failed(error, detected: detected);
  }

  void _failed(Object error, {bool launch = false, DateTime? detected}) {
    _retryPending = false;
    final decision = _recovery.failure(
      error,
      launch: launch,
      detected: detected,
      cleanupPending: _session != null || _reloadRequired,
    );
    _error = _recovery.describe(error);
    _failureKind = decision.kind;
    switch (decision.action) {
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
    // Freeze the client before isolating an unconfirmed session. Keep its
    // process handle if OS cleanup fails, even if the process may have exited.
    if (target == CoreTarget.desktop) {
      try {
        await _desktop.suspendForRecovery();
      } catch (error) {
        throw CoreException('系统代理尚未还原，已暂停内核切换：${errorText(error)}');
      }
      if (_exiting) return;
    }
    await session.close();
    if (identical(_session, session)) _session = null;
  }

  Future<void> stop() {
    if (_exiting) return Future.value();
    _cancelRecovery();
    return operations.run(() async {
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
        _failureKind = CoreFailureKind.environment;
        _onError(_error!);
        if (running && _session != null) {
          operations.requestStart();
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
      _failureKind = null;
    } catch (error) {
      _error = errorText(error);
      _failureKind = CoreFailureKind.environment;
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

  bool get _masterRequested =>
      target == CoreTarget.android ? vpnActive : desktopMasterRequested;

  // Capture the direction at submission. The VPN or desktop lease can
  // change while an earlier command is still using the writer.
  Future<void> toggleMaster() => _setMaster(!_masterRequested);

  Future<void> _setMaster(bool enable) => _serialize(() async {
    if (_masterRequested == enable) return;
    operations.requestStart();
    switch (target) {
      case CoreTarget.android:
        if (running) {
          await _switchVpn(enable);
        } else {
          await _start(enableVpn: true);
        }
      case CoreTarget.desktop:
        if (proxyRestoreRequired) {
          _onError('请先还原系统代理');
          return;
        }
        if (enable &&
            (_settings.resumeSystemProxyEnabled ||
                !_settings.resumeTunEnabled) &&
            !_allowsSystemProxy(_profile())) {
          _onError(_unreachableProxy);
          return;
        }
        await _changeDesktop(
          () => _desktop.setMaster(enable, running: running),
          restart:
              running &&
              localRouting != null &&
              localRouting!.tunEnabled !=
                  (enable && _settings.resumeTunEnabled),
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
    if (enabled && proxyRestoreRequired) {
      _onError('请先还原系统代理');
      return;
    }
    if (enabled && !running) {
      _onError('核心未启动，请先启动核心');
      return;
    }
    if (enabled && !_allowsSystemProxy(_profile())) {
      _onError(_unreachableProxy);
      return;
    }
    await _changeDesktop(() => _desktop.setSystemProxy(enabled));
  });

  Future<void> setTun(bool enabled) => _serialize(() async {
    if (target != CoreTarget.desktop) return;
    final actual = localRouting?.tunEnabled;
    final restart = running && actual != null && actual != enabled;
    if (!restart && _settings.tunEnabled == enabled && (running || !enabled)) {
      return;
    }
    operations.requestStart();
    await _changeDesktop(() => _desktop.setTun(enabled), restart: restart);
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

  Future<T> editWebRuntime<T>(
    Future<T> Function(MihomoApi api) update, {
    required bool fromProfileCommit,
  }) {
    // An offline command must not wait behind a handshake and run on success.
    final session = _writableWebSession;
    if (session == null) return Future.error(CoreStopped('服务未连接，设置未保存'));
    Future<T> apply() async {
      if (!identical(_writableWebSession, session)) {
        throw CoreStopped('服务已断开，设置未保存');
      }
      _beginRuntimeChange();
      try {
        return await update(session.api);
      } finally {
        _finishRuntimeChange();
      }
    }

    // ProfileLibrary already holds the writer until its catalog is published.
    return fromProfileCommit ? apply() : operations.run(apply);
  }

  Future<void> _changeDesktop(
    Future<void> Function() update, {
    bool restart = false,
  }) async {
    final wasTun = _settings.tunEnabled;
    _transition(CorePhase.reconfiguring);
    try {
      await update();
      if (_exiting) return;
      await _savePreference();
      if (_exiting) return;
      final needsRestart =
          running && (restart || wasTun != _settings.tunEnabled);
      if (needsRestart || (!running && _settings.proxyEnabled)) {
        // A user starting a stopped core here also gets a fresh exit budget.
        if (!running) _recovery.requestStart();
        if (needsRestart) await _closeSession();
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

  bool get perAppRulesPending {
    final session = _session;
    return vpnActive && session is AndroidCoreSession && !session.rulesCurrent;
  }

  // Only Save queues a refresh. Reconfiguration must not retry a rejected
  // policy or re-enable a VPN that was revoked during the write.
  Future<bool> refreshPerAppRules() async {
    var applied = false;
    await _serialize(() async {
      if (!perAppRulesPending) {
        applied = true;
        return;
      }
      await _switchVpn(true, refresh: true);
      applied = vpnActive && !perAppRulesPending;
    });
    return applied;
  }

  Future<void> _switchVpn(bool enabled, {bool refresh = false}) async {
    final session = _session! as AndroidCoreSession;
    _beginRuntimeChange();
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
    _finishRuntimeChange();
  }

  Future<void> _recoverAndroid(
    AndroidCoreSession session,
    Object error, {
    int? commandEpoch,
  }) async {
    if (error is AndroidSessionSuperseded) return _disconnect(error);
    try {
      final status = await session.waitForRecovery();
      if (_exiting) return;
      _status = status;
      await _syncVpnPreference();
    } catch (recovery) {
      if (_exiting) return;
      // Schedule reattachment under the new generation, after retiring
      // commands submitted while the native result was still ambiguous.
      if (commandEpoch != null) operations.retireSession(commandEpoch);
      await _disconnect(
        recovery is AndroidSessionSuperseded ? recovery : error,
      );
      return;
    }
    _finishRuntimeChange();
  }

  Future<void> applyProfile(Profile? active, ProfileTransaction transaction) {
    final epoch = operations.epoch;
    if (_exiting) return Future.error(CoreStopped('内核正在关闭，配置未保存'));
    return operations.run(() async {
      if (epoch != operations.epoch) throw CoreStopped('会话已更换，配置未保存');
      await applyQueuedProfile(active, transaction);
    });
  }

  /// The catalog transaction is already running in [operations]. Never queue
  /// a second write behind the one waiting for this result.
  Future<void> applyQueuedProfile(
    Profile? active,
    ProfileTransaction transaction,
  ) async {
    final epoch = operations.epoch;
    if (_exiting || phase == CorePhase.cleanupPending) {
      throw CoreStopped('内核正在关闭，配置未保存');
    }
    if (_reloadRequired) throw ProfilePublicationUncertain();
    if (target == CoreTarget.desktop &&
        (systemProxyMayBeActive || _settings.systemProxyEnabled) &&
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
      if (session != null) _beginRuntimeChange();
      await transaction.run(session, active);
    } catch (error) {
      if (!_exiting && session is AndroidCoreSession) {
        await _recoverAndroid(session, error, commandEpoch: epoch);
      } else if (!_exiting && error is RuntimeUncertain) {
        if (error is ProfilePublicationUncertain) _reloadRequired = true;
        operations.retireSession(epoch);
        await _disconnect(error);
      }
      rethrow;
    } finally {
      _profileChange!.complete();
      _profileChange = null;
      _finishRuntimeChange();
    }
  }

  Future<void> setMode(String mode) => _serialize(() async {
    final epoch = operations.epoch;
    final session = _local;
    final previousMode = session?.routing?.mode ?? _settings.mode;
    if (session != null) {
      _beginRuntimeChange();
      try {
        await session.setMode(mode);
      } catch (error) {
        if (_exiting) return;
        if (error is AndroidSessionSuperseded || error is RuntimeUncertain) {
          operations.retireSession(epoch);
          await _disconnect(error);
        } else if (session is AndroidCoreSession) {
          await _recoverAndroid(session, error, commandEpoch: epoch);
        }
        final confirmed =
            session is AndroidCoreSession &&
            running &&
            session.routing?.mode == mode;
        if (!confirmed) {
          if (!_exiting) _onError(errorText(error));
          return;
        }
      } finally {
        _finishRuntimeChange();
      }
    }
    if (_exiting) return;
    if (session != null && previousMode != mode) {
      await session.clearConnectionsAfterChange();
    }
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
        operations.requestStart();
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
      _failureKind = CoreFailureKind.environment;
      _status = null;
      _transition(CorePhase.cleanupPending);
      rethrow;
    }
    _session = null;
    _status = null;
    _phase = CorePhase.closed;
  }
}
