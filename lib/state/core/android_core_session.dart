import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../client/runtime_snapshot.dart';
import '../../models/models.dart';
import '../../services/android_vpn.dart';
import '../../services/mihomo_api.dart' show ApiException;
import 'core_session.dart';

export '../../services/android_vpn.dart' show AndroidSessionSuperseded;

/// The Activity has a lease on a service, not ownership of its runtime file.
class AndroidCoreSession extends LocalCoreSession {
  AndroidCoreSession(
    super.api, {
    required int mixedPort,
    super.configuredMixedPort,
    required String lease,
    AndroidRuntime? initial,
    required this.settings,
  }) : _lease = lease,
       attached = initial == null,
       _initial = initial,
       super(mixedPort: mixedPort);

  @override
  RuntimeHost get host => RuntimeHost.android;

  final bool attached;
  final String _lease;
  late final _bridge = AndroidVpnBridge(
    _lease,
    Uri.parse(api.baseUrl).authority,
  );
  AndroidRuntime? _initial;
  final AppSettings settings;
  AndroidVpnState? _applied;
  int _probe = 0;
  String _version = '';
  String? startupWarning;

  bool get rulesCurrent {
    final applied = _applied;
    return applied != null &&
        applied.perAppMode == settings.effectivePerAppMode &&
        (applied.perAppMode == 'all' ||
            setEquals(applied.packages, settings.perAppSelected.toSet()));
  }

  int get _epoch {
    final state = _applied;
    if (closed || state == null) throw CoreStopped('内核服务已停止');
    return state.epoch;
  }

  @override
  Future<CoreStatus> start(VoidCallback onExit) async {
    if (closed) throw CoreStopped('内核服务已停止');
    if (!attached) {
      final runtime = _initial!;
      _initial = null;
      await _bridge.startCore(api.secret, runtime);
    }
    final status = await waitForRecovery();
    startupWarning = _applied?.error;
    return status;
  }

  @override
  Future<void> stop({required bool fast}) => _bridge.stopVpn();

  @override
  Future<CoreStatus> checkHealth() async {
    if (closed) throw CoreStopped('内核服务已停止');
    final probe = ++_probe;
    final state = await _bridge.getState();
    if (closed || !state.running) throw CoreStopped(state.error ?? '内核服务已停止');
    if (!state.started) throw _Starting();
    if (state.controller != _bridge.controller) throw CoreStopped('内核会话已更换');
    final status = await super.checkHealth();
    if (closed) throw CoreStopped('内核服务已停止');
    // A supervisor timeout doesn't cancel an outstanding platform read.
    if (probe != _probe || state.epoch < (_applied?.epoch ?? 0)) {
      throw _Starting();
    }
    _applied = state;
    _version = status.version;
    return CoreStatus(
      status.version,
      vpnActive: state.vpnActive,
      mixedPort: state.mixedPort,
    );
  }

  // One deadline covers the platform state read, the HTTP probe and retry
  // delays. An inaccessible listener is not permission to restart forwarding.
  Future<CoreStatus> waitForRecovery() async {
    var expired = false;
    Future<CoreStatus> poll() async {
      while (!closed && !expired) {
        try {
          final status = await checkHealth();
          // This read follows the service's serialized state query. A lost
          // command reply or a recreated Activity may have stale preferences.
          final snapshot = await api.control.snapshot(host: host);
          if (closed || expired) throw CoreStopped('内核服务已停止');
          if (snapshot.mixedPort != status.mixedPort) throw _Starting();
          acceptRouting(snapshot);
          return status;
        } on _Starting {
          // The service has not yet committed the new endpoint.
        } on ApiException {
          // The controller can start accepting requests slightly later.
        } on TimeoutException {
          // Keep retrying within the same deadline.
        }
        if (!closed && !expired) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
      throw CoreStopped('内核服务已停止');
    }

    return poll().timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        expired = true;
        throw CoreException('等待 Android 内核就绪超时');
      },
    );
  }

  // Only an explicit user action may display Android consent UI. Keep the
  // original epoch through the prompt: a concurrent revocation must win.
  Future<CoreStatus> switchVpn(bool enable) async {
    final epoch = _epoch;
    if (enable && !await _bridge.prepareVpn(epoch)) {
      throw CoreException('需要授予 VPN 权限才能开启');
    }
    if (closed) throw CoreStopped('内核服务已停止');
    final mode = settings.effectivePerAppMode;
    final packages = enable && mode != 'all'
        ? List<String>.of(settings.perAppSelected)
        : const <String>[];
    await _bridge.setVpnEnabled(enable, epoch, mode, packages);
    // The command is acknowledged only after the native transition and
    // durable recovery intent both succeeded, even if Flutter detached.
    if (closed) return CoreStatus(_version, vpnActive: enable);
    final status = await waitForRecovery();
    if (status.vpnActive != enable) {
      throw CoreException(enable ? 'VPN 未成功开启' : 'VPN 未成功关闭');
    }
    return status;
  }

  Future<CoreStatus> refreshRules() async {
    final epoch = _epoch;
    final mode = settings.effectivePerAppMode;
    if (_applied!.vpnActive && !rulesCurrent) {
      await _bridge.refreshRules(
        epoch,
        mode,
        mode == 'all' ? const [] : List<String>.of(settings.perAppSelected),
      );
    }
    return waitForRecovery();
  }

  @override
  Future<void> changeMode(String mode) => _bridge.setMode(_epoch, mode);

  Future<void> publishProfile(AndroidRuntime runtime, String catalogPath) =>
      _bridge.applyConfig(_epoch, runtime, catalogPath);
}

class _Starting extends CoreException {
  _Starting() : super('内核服务正在启动');
}
