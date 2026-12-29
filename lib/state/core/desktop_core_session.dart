import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/platform_adapter.dart';
import '../../utils/format.dart';
import 'core_session.dart';

class DesktopCoreSession extends LocalCoreSession {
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

  late final String _controller = Uri.parse(api.baseUrl).authority;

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
    final CoreStatus status;
    try {
      await _launch;
    } on CoreException catch (error) {
      throw CoreStartupRejected(error.message);
    }
    try {
      status = await _waitForApi();
    } finally {
      await PlatformAdapter.releaseBootstrap(_controller);
    }
    await _waitForListeners();
    _checkProcess();
    return status;
  }

  void _checkProcess({bool starting = false}) {
    final code = PlatformAdapter.coreExitCode(_controller);
    if (code != null) {
      final failure = PlatformAdapter.coreStartupFailure(_controller);
      final message = failure.message ?? '内核已退出（退出码 $code）';
      if (starting && (code == 2 || code == 64)) {
        throw CoreStartupRejected(
          message,
          kind: failure.kind == 'config'
              ? CoreFailureKind.config
              : CoreFailureKind.environment,
        );
      }
      throw CoreStopped(message);
    }
  }

  @override
  Future<CoreStatus> checkHealth() async {
    _checkProcess();
    try {
      return await super.checkHealth();
    } catch (_) {
      // Elevated macOS cores have no Process.exitCode callback.
      if (!closed && await PlatformAdapter.coreExited(_controller)) {
        throw CoreStopped('内核进程已退出，正在自动重启…');
      }
      rethrow;
    }
  }

  Future<CoreStatus> _waitForApi() async {
    final timeout = Duration(seconds: elevated ? 55 : 25);
    final elapsed = Stopwatch()..start();
    Object? lastError;
    while (!closed && elapsed.elapsed < timeout) {
      _checkProcess(starting: true);
      try {
        final version = await api.getVersion().timeout(
          const Duration(seconds: 2),
        );
        return CoreStatus(version, mixedPort: mixedPort);
      } catch (e) {
        lastError = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    throw CoreException(
      PlatformAdapter.coreStartupFailure(_controller).message ??
          (elevated
              ? '内核启动超时（若弹出管理员授权窗口，请完成授权后重试）'
              : '内核启动超时：${lastError ?? '无响应'}'),
    );
  }

  Future<void> _waitForListeners() async {
    final elapsed = Stopwatch()..start();
    Object? lastError;
    var mixedReady = false;
    while (!closed && elapsed.elapsed < const Duration(seconds: 8)) {
      _checkProcess(starting: true);
      try {
        final snapshot = await api.control
            .snapshot(host: host)
            .timeout(const Duration(seconds: 2));
        mixedReady = snapshot.mixedPort == mixedPort;
        if (mixedReady && snapshot.tunEnabled == elevated) {
          acceptRouting(snapshot);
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
    if (!elevated) throw CoreException('普通模式下检测到意外的 TUN 接管');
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
