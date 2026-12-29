import '../../models/models.dart';
import '../../services/android_vpn.dart' show AndroidSessionSuperseded;
import '../../services/key_value_store.dart' show ProfilePublicationUncertain;
import '../../services/mihomo_api.dart';
import '../../utils/format.dart';
import 'core_session.dart';

enum RecoveryAction { retry, waitForForeground, manual, login, superseded }

typedef RecoveryDecision = ({RecoveryAction action, CoreFailureKind kind});

/// A failed launch, a lost process and a failed control request are different
/// events. The supervisor filters control failures before they get here.
class RecoveryPolicy {
  RecoveryPolicy(this.target, {this.now = DateTime.now});

  final CoreTarget target;
  // Unlike Linux's monotonic Stopwatch, wall time advances during suspend.
  final DateTime Function() now;
  final _recentExits = <DateTime>[];
  bool get _tooManyExits => _recentExits.length >= 3;
  bool _connected = false;
  int _failedLaunches = 0;
  bool _reattach = false;
  bool _foreground = true;
  bool _needsLogin = false;

  bool get needsLogin => _needsLogin;
  bool get hasWebSession => target == CoreTarget.web && _connected;
  bool get webPaused => target == CoreTarget.web && !_foreground;
  bool get canRetry =>
      !_needsLogin && (target == CoreTarget.desktop || _foreground);
  bool get waitingForService => _reattach && _foreground;

  void setForeground(bool value) => _foreground = value;
  void expireLogin() {
    _needsLogin = true;
    _connected = false;
  }

  void requestStart() {
    _needsLogin = false;
    _failedLaunches = 0;
    _recentExits.clear();
  }

  void stop() {
    _reattach = false;
    _connected = false;
  }

  void lostService() => _reattach = true;

  void connected() {
    _connected = true;
    _failedLaunches = 0;
    _reattach = false;
  }

  CoreFailureKind _kindOf(Object error) {
    if (error is FormatException) return CoreFailureKind.config;
    if (error is CoreStartupRejected) return error.kind;
    if (error is ProfilePublicationUncertain) {
      return CoreFailureKind.publicationUncertain;
    }
    return CoreFailureKind.environment;
  }

  RecoveryDecision failure(
    Object error, {
    required bool launch,
    required bool cleanupPending,
    DateTime? detected,
  }) {
    final kind = _kindOf(error);
    if (cleanupPending) {
      return (action: RecoveryAction.manual, kind: kind);
    }
    switch (target) {
      case CoreTarget.android:
        if (error is AndroidSessionSuperseded) {
          return (action: RecoveryAction.superseded, kind: kind);
        }
        if (!_reattach) {
          return (action: RecoveryAction.manual, kind: kind);
        }
        return (
          action: _foreground
              ? RecoveryAction.retry
              : RecoveryAction.waitForForeground,
          kind: kind,
        );
      case CoreTarget.desktop:
        if (launch) {
          _failedLaunches++;
        } else if (error is CoreStopped) {
          // Healthy probes reset the backoff, not the rolling exit budget.
          final at = detected ?? now();
          final cutoff = at.subtract(const Duration(minutes: 5));
          _recentExits
            ..removeWhere((exit) => !exit.isAfter(cutoff) || exit.isAfter(at))
            ..add(at);
        }
        if (error is FormatException ||
            error is CoreStartupRejected ||
            _tooManyExits ||
            _failedLaunches >= 3) {
          return (action: RecoveryAction.manual, kind: kind);
        }
        return (action: RecoveryAction.retry, kind: kind);
      case CoreTarget.web:
        if (error is ApiException && error.statusCode == 401) expireLogin();
        if (needsLogin) return (action: RecoveryAction.login, kind: kind);
        if (!_connected && error is ApiException && error.statusCode == 404) {
          return (action: RecoveryAction.manual, kind: kind);
        }
        return (action: RecoveryAction.retry, kind: kind);
    }
  }

  String describe(Object error) {
    if (target == CoreTarget.desktop && _tooManyExits) {
      return '内核连续异常退出，已暂停自动重启，请检查日志后重试';
    }
    if (needsLogin) return '需要登录：请打开启动日志中的登录链接';
    if (target == CoreTarget.web && error is ApiException) {
      if (error.statusCode == 404) {
        return '未找到 Clash-X Web 后端，请启动 clashx-web 服务';
      }
      if (error.isTimeout) return '连接 Clash-X 服务超时，请确认服务仍在运行且未被本机代理拦截';
    }
    return errorText(error);
  }
}
