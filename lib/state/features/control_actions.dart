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

  bool get canSelectProfile =>
      !webReadOnly &&
      switchingProfileId == null &&
      !_checkingProfile &&
      updatingProfiles.isEmpty;

  bool get canUpdateSubscriptions =>
      !webReadOnly && switchingProfileId == null && !_checkingProfile;

  bool canUpdateProfile(Profile profile) =>
      profile.isSubscription &&
      canUpdateSubscriptions &&
      !updatingProfiles.contains(profile.id);

  bool get canUpdateAllProfiles => canUpdateSubscriptions;

  String get powerAction {
    if (isAndroid) return proxyMasterOn ? '断开 VPN' : '连接 VPN';
    if (!_core.desktopMasterRequested) return '开启代理';
    return running ? '关闭代理' : '取消代理恢复';
  }

  RecoveryNotice? get recoveryNotice {
    if (connecting || !proxyRestoreRequired) return null;
    return (
      title: '系统代理待还原',
      message: '部分应用可能无法联网。请重试还原，若仍失败，请检查系统网络设置中的本地代理地址。',
      action: '还原代理',
      retry: () => setSystemProxy(false),
    );
  }
}
