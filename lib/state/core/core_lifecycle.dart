import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/runtime_config.dart' show runtimeTunEnabled;
import '../../models/models.dart';
import '../../models/profile_catalog.dart';
import '../../services/mihomo_api.dart';
import '../../services/platform_adapter.dart';
import '../../utils/format.dart';
import '../features/settings_store.dart';
import '../serial_executor.dart';
import 'android_core_session.dart';
import 'core_launcher.dart';
import 'core_session.dart';
import 'core_supervisor.dart';
import 'desktop_proxy.dart';

enum CorePhase { idle, starting, running, reconfiguring, stopping, closed }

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
  final _operations = SerialExecutor();
  Future<void>? _shutdown;
  CoreSession? _session;
  CoreStatus? _status;
  CorePhase _phase = CorePhase.idle;
  String? _error;
  bool _needsLogin = false;
  bool _webConnectedBefore = false;
  bool _foreground = true;
  bool _recoveringAndroid = false;
  bool _controllerUnavailable = false;

  CorePhase get phase => _phase;
  bool get closed => phase == CorePhase.closed;
  bool get running => _status != null && !closed;
  bool get busy => phase != CorePhase.idle && phase != CorePhase.running;
  bool get vpnActive => running && _status!.vpnActive;
  bool get systemProxyMayBeActive =>
      target == CoreTarget.desktop && _desktop.mayBeActive;
  String? get error => _error;
  bool get needsLogin => _needsLogin;
  bool get reconnecting =>
      target == CoreTarget.web &&
      !_needsLogin &&
      (phase == CorePhase.stopping || phase == CorePhase.starting);
  String get version => _status?.version ?? '';
  int? get pid => _session?.pid;
  MihomoApi? get api => running ? _session!.api : null;
  AppSettings get _settings => _store.value;

  Future<void> _serialize(Future<void> Function() action) =>
      _operations.run(() async {
        if (!closed) await action();
      });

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

  Future<void> start({bool silent = false}) => _serialize(() => _start(silent));

  void setForeground(bool foreground) {
    _foreground = foreground;
    if (!foreground || closed) return;
    if (_recoveringAndroid) {
      unawaited(_retryAndroid());
    } else if (running) {
      _supervisor.probe();
    }
  }

  Future<void> _retryAndroid() => _serialize(() async {
    if (!_recoveringAndroid || !_foreground) return;
    await _start(true);
  });

  Future<void> _start(bool silent, {bool? vpn}) async {
    if (running || closed) return;
    _supervisor.cancel();
    _error = null;
    _needsLogin = false;
    try {
      if (_session != null) await _closeSession();
      if (closed) return;
      _transition(CorePhase.starting);
      await _openWithFallback(silent: silent);
    } catch (error) {
      if (!closed) _failed(error);
      return;
    }
    if (closed) return;
    if (target == CoreTarget.android) {
      final android = _session! as AndroidCoreSession;
      final requested = vpn ?? android.vpnRequested ?? _settings.proxyEnabled;
      if (!vpnActive && requested) {
        await _switchVpn(true);
        return;
      }
      if (_settings.proxyEnabled != vpnActive) {
        _settings.proxyEnabled = vpnActive;
        await _savePreference();
      }
    }
    if (target == CoreTarget.desktop) {
      try {
        await _desktop.restoreAfterStart();
      } catch (error) {
        if (closed) return;
        await _savePreference();
        if (!closed) _onError(errorText(error));
      }
    }
    if (!closed) _ready();
  }

  Future<void> _openWithFallback({required bool silent}) async {
    final elevated =
        target == CoreTarget.desktop &&
        _settings.proxyEnabled &&
        _settings.tunEnabled;
    try {
      await _open(elevated);
    } catch (error) {
      if (!elevated || closed || _session != null) rethrow;
      _settings.tunEnabled = false;
      _settings.proxyEnabled = _settings.systemProxyEnabled;
      await _savePreference();
      if (closed) return;
      _transition(CorePhase.starting);
      await _open(false);
      if (!silent && !closed) {
        _onError('${errorText(error)}，已以普通模式启动（未启用 TUN）');
      }
    }
  }

  Future<void> _open(bool elevated) async {
    final preferred = _settings.mixedPort;
    final session = await _launcher.prepare(
      target: target,
      settings: _settings,
      profile: _profile(),
      elevated: elevated,
    );
    if (closed) {
      session.detach();
      return;
    }
    _session = session;
    if (target == CoreTarget.web) {
      session.api.onUnauthorized = (error) {
        if (closed || !identical(session, _session) || _needsLogin) return;
        _needsLogin = true;
        _onChanged();
        if (running) _reportLoss(session, error);
      };
    }
    try {
      final status = await session.start(() {
        _reportLoss(session, CoreStopped('内核意外退出，正在自动重启…'));
      });
      if (closed) return;
      if (target == CoreTarget.web) {
        final catalog = await session.api.getProfiles();
        if (closed) return;
        onWebProfiles(catalog!);
        _webConnectedBefore = true;
      }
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
          _recoveringAndroid =
              _recoveringAndroid || session.attached || error is CoreStopped;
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

  void _ready({bool reconcileRules = false}) {
    final session = _session!;
    _recoveringAndroid = false;
    _controllerUnavailable = false;
    _supervisor.watch(
      session,
      onLost: (error) =>
          _reportLoss(session, error, watch: _supervisor.generation),
      onUnreachable: () {
        _controllerUnavailable = true;
        onDiagnostic?.call('内核控制接口暂时无响应，保留现有代理并继续检测');
      },
      onHealthy: (status) {
        if (_controllerUnavailable) {
          _controllerUnavailable = false;
          onDiagnostic?.call('内核控制接口已恢复');
        }
        if (status.vpnActive == vpnActive && status.version == version) return;
        final vpnChanged = status.vpnActive != vpnActive;
        _status = status;
        if (vpnChanged && target == CoreTarget.android) {
          _settings.proxyEnabled = status.vpnActive;
          unawaited(_savePreference());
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
      _recoveringAndroid = true;
      onDiagnostic?.call('Android 内核连接已断开，将重新检查原生服务');
      _failed(error);
      return;
    }
    try {
      await _closeSession();
    } catch (stopError) {
      if (!closed) _failed(stopError);
      return;
    }
    if (!closed) _failed(error);
  }

  void _failed(Object error) {
    _error = errorText(error);
    if (target == CoreTarget.web) {
      if (error is ApiException) {
        _needsLogin = error.statusCode == 401;
        if (_needsLogin) _error = '需要登录：请打开启动日志中的登录链接';
        if (error.statusCode == 404) {
          _error = '未找到 Clash-X Web 后端，请启动 clashx-web 服务';
        } else if (error.isTimeout) {
          _error = '连接 Clash-X 服务超时，请确认服务仍在运行且未被本机代理拦截';
        }
      }
      final retry =
          !_needsLogin &&
          (_webConnectedBefore ||
              !(error is ApiException && error.statusCode == 404));
      if (retry) {
        _supervisor.retry(() => unawaited(start(silent: true)));
        _transition(CorePhase.starting);
        return;
      }
    } else if (_recoveringAndroid) {
      if (_foreground) _supervisor.retry(() => unawaited(_retryAndroid()));
    } else {
      _onError(_error!);
      if (target == CoreTarget.desktop) {
        _supervisor.retry(() => unawaited(start(silent: true)));
      }
    }
    _transition(CorePhase.idle);
  }

  Future<void> _closeSession() async {
    if (closed) return;
    _supervisor.cancel();
    _status = null;
    final session = _session;
    if (session == null) return;
    _transition(CorePhase.stopping);
    await session.close();
    _session = null;
  }

  Future<void> stop() => _serialize(() async {
    _recoveringAndroid = false;
    _supervisor.cancel();
    _transition(CorePhase.stopping);
    if (target == CoreTarget.desktop && _desktop.mayBeActive) {
      try {
        await _desktop.disableForStop();
        await _savePreference();
      } catch (error) {
        if (closed) return;
        _error = errorText(error);
        _onError(_error!);
        if (running && _session != null) {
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
      if (!closed) _transition(CorePhase.idle);
    }
  });

  Future<void> toggleMaster() => _serialize(() async {
    switch (target) {
      case CoreTarget.android:
        if (running) {
          await _switchVpn(!vpnActive);
        } else {
          await _start(false, vpn: true);
        }
      case CoreTarget.desktop:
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
    await _changeDesktop(() => _desktop.setSystemProxy(enabled));
  });

  Future<void> setTun(
    bool enabled, {
    void Function(Map<String, dynamic>)? onConfigs,
  }) => _serialize(() async {
    if (target == CoreTarget.web) {
      final api = _session?.api;
      if (api == null) return;
      _transition(CorePhase.reconfiguring);
      try {
        await api.patchConfigs({
          'tun': {'enable': enabled},
        });
        final configs = await api.getConfigs();
        if (closed) return;
        _settings.tunEnabled = runtimeTunEnabled(configs) == true;
        onConfigs?.call(configs);
        if (_settings.tunEnabled != enabled) {
          _onError(enabled ? 'TUN 开启失败（后端可能缺少管理员权限）' : 'TUN 关闭失败');
        }
        await _savePreference();
      } catch (error) {
        if (!closed) _onError('切换 TUN 失败：${errorText(error)}');
      } finally {
        if (!closed) _transition(CorePhase.running);
      }
    } else if (target == CoreTarget.desktop &&
        _settings.tunEnabled != enabled) {
      await _changeDesktop(() => _desktop.setTun(enabled));
    }
  });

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
        await _start(false);
      } else if (!running && _settings.proxyEnabled) {
        await _start(false);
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
      await _switchVpn(true);
    }
  });

  Future<void> _switchVpn(bool enabled) async {
    final session = _session! as AndroidCoreSession;
    _supervisor.cancel();
    _transition(CorePhase.reconfiguring);
    try {
      final status = await session.switchVpn(enabled);
      if (closed) {
        _settings.proxyEnabled = status.vpnActive;
        await _savePreference();
        return;
      }
      _status = status;
      _settings.proxyEnabled = enabled;
      await _savePreference();
    } catch (error) {
      if (closed) return;
      if (!enabled) {
        _settings.proxyEnabled = false;
        await _savePreference();
        if (closed) return;
      }
      await _recoverAndroid(session, error);
      if (!closed && running) _onError(errorText(error));
      return;
    }
    if (!closed) _ready(reconcileRules: enabled);
  }

  Future<void> _recoverAndroid(AndroidCoreSession session, Object error) async {
    try {
      final status = await session.waitForRecovery();
      if (closed) return;
      _status = status;
    } catch (_) {
      if (closed) return;
      await _disconnect(error);
      return;
    }
    _ready();
  }

  Future<String> commitWebProfile(
    ProfileChange change,
    String Function(Map<String, dynamic> live) runtimeYaml,
  ) {
    final session = _session;
    return _operations.run(() async {
      if (!running ||
          session == null ||
          !identical(_session, session) ||
          _needsLogin) {
        throw CoreStopped('服务未连接，配置未保存');
      }
      if (!change.apply) return session.api.putProfile(change, null);
      _supervisor.cancel();
      _transition(CorePhase.reconfiguring);
      try {
        final live = await session.api.getConfigs();
        if (closed || _needsLogin) throw CoreStopped('服务未连接，配置未保存');
        return await session.api.putProfile(change, runtimeYaml(live));
      } finally {
        if (!closed && phase == CorePhase.reconfiguring) _ready();
      }
    });
  }

  Future<void> applyConfig(String Function() yaml) => _serialize(() async {
    if (target == CoreTarget.web) {
      throw StateError(
        'Web configuration must be applied through the profile catalog',
      );
    }
    final payload = yaml();
    if (!running) return;
    final session = _session!;
    _supervisor.cancel();
    _transition(CorePhase.reconfiguring);
    try {
      await session.applyConfig(payload);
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
      if (running) await _session!.setMode(mode);
    } catch (error) {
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
    _supervisor.cancel();
    final session = _session;
    _phase = CorePhase.closed;
    // The Android service owns the VPN even while an Activity is attaching.
    if (target == CoreTarget.android) {
      session?.detach();
    } else if (session != null) {
      unawaited(
        session.close().catchError((Object e) {
          debugPrint('Core disposal failed: $e');
        }),
      );
    }
    _session = null;
    _status = null;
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
    _supervisor.cancel();
    final policy = ShutdownPolicy(fast: fast, platform: defaultTargetPlatform);
    final session = _session;
    if (target == CoreTarget.desktop) {
      try {
        // The proxy must be restored while the core is still reachable.
        await _desktop
            .restoreOnExit(fast: policy.fast)
            .timeout(policy.proxyTimeout);
      } catch (_) {
        _shutdown = null;
        if (_status != null && session != null && !session.closed) {
          _ready();
        } else {
          _phase = CorePhase.idle;
          _onChanged();
        }
        rethrow;
      }
    }
    try {
      await session?.close(fast: policy.fast).timeout(policy.coreTimeout);
    } finally {
      _session = null;
      _status = null;
      if (target == CoreTarget.desktop) PlatformAdapter.disposeAll();
    }
  }
}
