part of '../app_controller.dart';

typedef RecoveryNotice = ({
  String title,
  String message,
  String action,
  Future<void> Function() retry,
});

/// Shared by controls, keyboard commands and the controller's entry points.
/// Re-evaluate each action when invoked because a dialog can outlive a reload.
extension ControlActions on AppController {
  bool get canTogglePower => !isWeb && !masterBusy && !proxyRestoreRequired;

  bool get canSetTun => supportsTun && !masterBusy && !webReadOnly;

  bool get canSetSystemProxy =>
      supportsSystemProxy && running && !masterBusy && !proxyRestoreRequired;

  // Mode changes can queue while the core applies an earlier change.
  bool get canSetMode => !routingReadOnly;

  // The monitor also consults _canProbeExit while its probe is running.
  bool get canCheckExit => _canProbeExit && !checkingExitIp;

  bool canUpdateProfile(Profile profile) =>
      profile.isSubscription &&
      !webReadOnly &&
      !updatingProfiles.contains(profile.id);

  bool get vpnUnconfirmed => isAndroid && !running && coreError != null;

  String get powerAction {
    if (isAndroid) {
      if (vpnUnconfirmed) return '重新连接并开启 VPN';
      return proxyMasterOn ? '断开 VPN' : '连接 VPN';
    }
    if (!_core.desktopMasterRequested) return '开启代理';
    return running ? '关闭代理' : '取消代理恢复';
  }

  RecoveryNotice? get recoveryNotice {
    if (connecting) return null;
    if (proxyRestoreRequired) {
      return (
        title: '系统代理待还原',
        message: '部分应用可能无法联网。请重试还原，若仍失败，请检查系统网络设置中的本地代理地址。',
        action: '还原代理',
        retry: running ? () => setSystemProxy(false) : stopLocal,
      );
    }
    final message = coreError;
    if (running || message == null) return null;
    final title = cleanupPending
        ? '内核退出待确认'
        : reloadRequired
        ? '配置库待核对'
        : vpnUnconfirmed
        ? 'VPN 状态待确认'
        : null;
    if (title == null) return null;
    return (
      title: title,
      message: message,
      action: reloadRequired ? '重新加载' : '重试',
      retry: reconnect,
    );
  }
}
