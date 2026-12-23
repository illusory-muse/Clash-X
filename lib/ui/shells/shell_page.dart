import 'package:flutter/material.dart';

import '../../state/app_controller.dart';
import '../views/connections/connections_view.dart';
import '../views/control/control_view.dart';
import '../views/logs/logs_view.dart';
import '../views/profiles/profiles_view.dart';
import '../views/proxies/proxies_view.dart';
import '../views/tools/per_app_view.dart';
import '../views/tools/tools_view.dart';
import '../widgets/navigation.dart';

/// Names match the controller's tab IDs. Declaration order drives the mobile
/// slide transition. Tool pages share the Tools tab and its back destination.
enum ShellPage {
  control('首页', cxIconHome),
  proxies('节点', cxIconProxies),
  profiles('配置', cxIconProfiles),
  tools('工具', cxIconTools),
  connections.tool('活跃连接'),
  logs.tool('内核日志'),
  perapp.tool('分应用代理');

  const ShellPage(this.mobileLabel, this.mobileIcon);
  const ShellPage.tool(this.mobileLabel) : mobileIcon = null;

  final String mobileLabel;
  final IconData? mobileIcon;
  bool get toolSubpage => mobileIcon == null;
  ShellPage get mobileTab => toolSubpage ? tools : this;

  static final _byTab = values.asNameMap();
  static ShellPage fromTab(String tab) => _byTab[tab] ?? control;

  // Build from the selected page so an outgoing animated page keeps its
  // original content after the controller has switched to another tab.
  Widget content(
    AppController c, {
    required bool isMobile,
    bool compactSearch = false,
  }) {
    final closeSearch = isMobile && c.mobileSearchOpen
        ? c.toggleMobileSearch
        : null;
    return switch (this) {
      proxies =>
        isMobile
            ? ProxiesView(
                isMobile: true,
                onCloseMobileSearch: closeSearch,
                compactSearch: compactSearch,
              )
            : const ProxiesView(isMobile: false),
      profiles =>
        isMobile
            ? const ProfilesView(isMobile: true)
            : const ProfilesView(isMobile: false),
      connections =>
        isMobile
            ? ConnectionsView(isMobile: true, onCloseMobileSearch: closeSearch)
            : const ConnectionsView(isMobile: false),
      logs when closeSearch != null => LogsView(
        isMobile: true,
        onCloseMobileSearch: closeSearch,
      ),
      logs =>
        isMobile
            ? const LogsView(isMobile: true)
            : const LogsView(isMobile: false),
      tools when isMobile => const MobileToolsView(),
      perapp when isMobile => const MobilePerAppView(),
      _ => ControlView(controller: c, isMobile: isMobile),
    };
  }
}
