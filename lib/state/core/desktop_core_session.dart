import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/platform_adapter.dart';
import '../../utils/format.dart';
import 'core_session.dart';

class DesktopCoreSession extends CoreSession {
  DesktopCoreSession(
    super.api, {
    required int mixedPort,
    super.configuredMixedPort,
    required this.home,
    required this.runtimePath,
    required this.seedHome,
    required this.elevated,
  }) : super(mixedPort: mixedPort);

  final String home;
  final String runtimePath;
  final String seedHome;
  final bool elevated;
  Future<void>? _launch;

  String get _controller => Uri.parse(api.baseUrl).authority;

  @override
  int? get pid => PlatformAdapter.corePid(_controller);

  @override
  Future<CoreStatus> start(VoidCallback onExit) async {
    _launch = PlatformAdapter.launchCore(
      homeDir: home,
      configPath: runtimePath,
      controller: _controller,
      secret: api.secret,
      elevated: elevated,
      seedHome: seedHome,
      onExit: onExit,
    );
    await _launch;
    final status = await _waitForApi();
    await _waitForListeners();
    _checkProcess();
    return status;
  }

  void _checkProcess() {
    final code = PlatformAdapter.coreExitCode(_controller);
    if (code != null) {
      throw CoreStopped(_startupError() ?? '内核已退出（退出码 $code）');
    }
  }

  @override
  Future<CoreStatus> checkHealth() async {
    _checkProcess();
    return super.checkHealth();
  }

  Future<CoreStatus> _waitForApi() async {
    final timeout = Duration(seconds: elevated ? 55 : 25);
    final elapsed = Stopwatch()..start();
    Object? lastError;
    while (!closed && elapsed.elapsed < timeout) {
      _checkProcess();
      try {
        final version = await api.getVersion().timeout(
          const Duration(seconds: 2),
        );
        return CoreStatus(version);
      } catch (e) {
        lastError = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    throw CoreException(
      _startupError() ??
          (elevated
              ? '内核启动超时（若弹出管理员授权窗口，请完成授权后重试）'
              : '内核启动超时：${lastError ?? '无响应'}'),
    );
  }

  String? _startupError() {
    final lines = PlatformAdapter.coreOutput(_controller)?.split('\n');
    const prefix = 'INIT_ERROR:';
    for (final line in lines?.reversed ?? const <String>[]) {
      if (line.startsWith(prefix)) return line.substring(prefix.length).trim();
    }
    return null;
  }

  Future<void> _waitForListeners() async {
    final elapsed = Stopwatch()..start();
    Object? lastError;
    var mixedReady = false;
    while (!closed && elapsed.elapsed < const Duration(seconds: 8)) {
      _checkProcess();
      try {
        final configs = await api.getConfigs().timeout(
          const Duration(seconds: 2),
        );
        mixedReady = configs['mixed-port'] == mixedPort;
        final tun = configs['tun'];
        if (mixedReady && (!elevated || tun is Map && tun['enable'] == true)) {
          if (elevated) {
            // The routes may still be settling when the controller reports TUN up.
            await Future<void>.delayed(const Duration(milliseconds: 350));
          }
          return;
        }
      } catch (e) {
        lastError = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    final detail = lastError == null ? '' : '（${errorText(lastError)}）';
    if (!mixedReady) throw CoreException('代理端口 $mixedPort 未就绪$detail');
    throw CoreException('TUN 启动失败：内核未能启用虚拟网卡$detail');
  }

  @override
  Future<void> stop({required bool fast}) async {
    // A quit can arrive while Process.start or the elevation prompt is pending.
    try {
      await _launch;
    } catch (_) {
      // A rejected launch has no process handle to release.
      return;
    }
    await PlatformAdapter.stopCore(
      controller: _controller,
      secret: api.secret,
      fast: fast,
    );
  }
}
