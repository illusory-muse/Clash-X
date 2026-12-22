import '../../models/models.dart';
import '../../services/android_vpn.dart' show AndroidSessionSuperseded;
import '../../services/mihomo_api.dart';
import '../../utils/format.dart';
import 'core_session.dart';

enum RecoveryAction { retry, waitForForeground, manual, login, superseded }

/// A failed launch, a lost process and a failed control request are different
/// events. The supervisor filters control failures before they get here.
class RecoveryPolicy {
  RecoveryPolicy(this.target);

  final CoreTarget target;
  bool _connected = false;
  int _failedLaunches = 0;
  bool _reattach = false;
  bool _foreground = true;
  bool _needsLogin = false;

  bool get needsLogin => _needsLogin;
  bool get canRetry =>
      !_needsLogin && (target != CoreTarget.android || _foreground);
  bool get waitingForService => _reattach && _foreground;

  void setForeground(bool value) => _foreground = value;
  void expireLogin() => _needsLogin = true;
  void requestStart() {
    _needsLogin = false;
    _failedLaunches = 0;
  }

  void stop() => _reattach = false;
  void lostService() => _reattach = true;

  void connected() {
    _connected = true;
    _failedLaunches = 0;
    _reattach = false;
  }

  RecoveryAction failure(
    Object error, {
    required bool launch,
    required bool cleanupPending,
  }) {
    if (cleanupPending) return RecoveryAction.manual;
    switch (target) {
      case CoreTarget.android:
        if (error is AndroidSessionSuperseded) return RecoveryAction.superseded;
        if (!_reattach) return RecoveryAction.manual;
        return _foreground
            ? RecoveryAction.retry
            : RecoveryAction.waitForForeground;
      case CoreTarget.desktop:
        if (launch) _failedLaunches++;
        if (error is FormatException ||
            error is CoreStartupRejected ||
            _failedLaunches >= 3) {
          return RecoveryAction.manual;
        }
        return RecoveryAction.retry;
      case CoreTarget.web:
        if (error is ApiException && error.statusCode == 401) expireLogin();
        if (needsLogin) return RecoveryAction.login;
        if (!_connected && error is ApiException && error.statusCode == 404) {
          return RecoveryAction.manual;
        }
        return RecoveryAction.retry;
    }
  }

  String describe(Object error) {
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
