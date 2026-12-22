import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/runtime_config.dart';
import '../../models/models.dart';
import '../../services/android_vpn.dart';
import '../../services/platform_adapter.dart';
import '../../utils/format.dart';
import 'core_session.dart';

class AndroidCoreSession extends CoreSession {
  AndroidCoreSession(
    super.api, {
    required int mixedPort,
    super.configuredMixedPort,
    this.attached = false,
    this.vpnRequested,
    required this.runtimePath,
    required this.settings,
  }) : super(mixedPort: mixedPort);

  final bool attached;
  final bool? vpnRequested;
  String get _controller => Uri.parse(api.baseUrl).authority;
  final String runtimePath;
  final AppSettings settings;
  String? _appliedMode;
  List<String> _appliedPackages = const [];
  String _version = '';

  bool get rulesCurrent =>
      _appliedMode == settings.effectivePerAppMode &&
      (_appliedMode == 'all' ||
          listEquals(_appliedPackages, settings.perAppSelected));

  @override
  Future<CoreStatus> start(VoidCallback onExit) async {
    if (attached) return waitForRecovery();
    await _startLocal();
    return _waitReady(false);
  }

  Future<void> _startLocal() => AndroidVpnBridge.startCore(
    mixedPort: mixedPort!,
    controller: _controller,
    secret: api.secret,
  );

  @override
  Future<void> stop({required bool fast}) =>
      AndroidVpnBridge.stopVpn(_controller);

  @override
  Future<CoreStatus> checkHealth() async {
    final state = await AndroidVpnBridge.getState();
    if (!state.running) throw CoreStopped(state.error ?? '内核服务已停止');
    if (!state.started) throw CoreException('内核服务正在启动');
    if (state.controller != _controller) throw CoreStopped('内核会话已更换');
    final status = await super.checkHealth();
    _version = status.version;
    return CoreStatus(status.version, vpnActive: state.vpnActive);
  }

  // The service acknowledges the native operation. Its HTTP listener may
  // become reachable slightly later, independently of command completion.
  Future<CoreStatus> waitForRecovery() => _waitReady(null);

  Future<CoreStatus> _waitReady(bool? expectVpn) async {
    final elapsed = Stopwatch()..start();
    while (!closed) {
      try {
        final status = await checkHealth();
        if (expectVpn != null && status.vpnActive != expectVpn) {
          throw CoreException(expectVpn ? 'VPN 未成功开启' : 'VPN 未成功关闭');
        }
        return status;
      } on CoreException {
        rethrow;
      } catch (_) {
        if (elapsed.elapsed >= const Duration(seconds: 25)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    throw CoreStopped('内核服务已停止');
  }

  Future<CoreStatus> switchVpn(bool enable) async {
    if (enable && !await AndroidVpnBridge.prepareVpn()) {
      throw CoreException('需要授予 VPN 权限才能开启');
    }
    if (closed) throw CoreStopped('内核服务已停止');
    await _setVpn(enable);
    // The native command completed even if the Activity detached while it ran.
    // Report that result so persisted intent can follow the service state.
    if (closed) return CoreStatus(_version, vpnActive: enable);
    return _waitReady(enable);
  }

  Future<void> _setVpn(bool enable) async {
    final mode = settings.effectivePerAppMode;
    final packages = enable && mode != 'all'
        ? List<String>.of(settings.perAppSelected)
        : const <String>[];
    await AndroidVpnBridge.setVpnEnabled(
      enable,
      controller: _controller,
      perAppMode: mode,
      packages: packages,
    );
    _appliedMode = enable ? mode : null;
    _appliedPackages = packages;
  }

  Future<String> _readRuntime() async {
    final yaml = await PlatformAdapter.readText(runtimePath);
    if (yaml == null) throw CoreException('无法读取当前运行时配置');
    if (closed) throw CoreStopped('内核服务已停止');
    return yaml;
  }

  @override
  Future<void> setMode(String mode) async {
    final previous = await _readRuntime();
    await PlatformAdapter.writeText(
      runtimePath,
      runtimeWithMode(previous, mode),
    );
    try {
      await api.cxSetMode(mode);
    } catch (_) {
      await PlatformAdapter.writeText(runtimePath, previous);
      rethrow;
    }
  }

  @override
  Future<void> applyConfig(String yaml) async {
    final previous = await _readRuntime();
    if (previous == yaml) return;
    final state = await AndroidVpnBridge.getState();
    if (closed || !state.running) throw CoreStopped('内核服务已停止');
    if (state.controller != _controller) throw CoreStopped('内核会话已更换');
    await PlatformAdapter.writeText(runtimePath, yaml);
    try {
      await _reload(state.vpnActive);
    } catch (error) {
      await PlatformAdapter.writeText(runtimePath, previous);
      if (!closed) {
        try {
          await _startLocal();
          if (state.vpnActive) {
            await _reload(true);
          } else {
            await _waitReady(false);
          }
        } catch (rollback) {
          throw CoreException(
            '${errorText(error)}；恢复配置失败：${errorText(rollback)}',
          );
        }
      }
      rethrow;
    }
  }

  Future<void> _reload(bool vpn) async {
    if (closed) throw CoreStopped('内核服务已停止');
    if (vpn) {
      await _setVpn(true);
    } else {
      await _startLocal();
    }
    await _waitReady(vpn);
  }
}
