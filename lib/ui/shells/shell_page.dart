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
/// slide transition. Each layout determines the parent of a secondary page.
enum ShellPage {
  control('控制', cxIconControl, mobileLabel: '首页', mobileIcon: cxIconHome),
  proxies('节点', cxIconProxies),
  profiles('配置', cxIconProfiles),
  tools('工具', cxIconTools),
  connections.tool('连接', cxIconConnections, '活跃连接'),
  logs.tool('日志', cxIconLogs, '内核日志'),
  perapp.tool('分应用', cxIconPerApp, '分应用代理');

  const ShellPage(
    this.label,
    this.icon, {
    String? mobileLabel,
    IconData? mobileIcon,
  }) : mobileLabel = mobileLabel ?? label,
       mobileIcon = mobileIcon ?? icon;
  const ShellPage.tool(this.label, this.icon, this.mobileLabel)
    : mobileIcon = null;

  final String label;
  final IconData icon;
  final String mobileLabel;
  final IconData? mobileIcon;
  bool get isFeed => this == connections || this == logs;
  bool get toolSubpage => mobileIcon == null;
  ShellPage get mobileTab => toolSubpage ? tools : this;

  // Tools may still be on screen after expanding a phone-sized window.
  ShellPage get wideTab => this == perapp || this == tools ? control : this;
  static final wideTabs = values.where((page) => page.wideTab == page);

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
      proxies => ProxiesView(
        isMobile: isMobile,
        onCloseMobileSearch: closeSearch,
        compactSearch: compactSearch,
      ),
      profiles => ProfilesView(isMobile: isMobile),
      connections => ConnectionsView(
        isMobile: isMobile,
        onCloseMobileSearch: closeSearch,
      ),
      // Log rows listen to their own store. Preserve the const view across
      // unrelated controller notifications while the search bar is closed.
      logs when closeSearch != null => LogsView(
        isMobile: true,
        onCloseMobileSearch: closeSearch,
      ),
      logs =>
        isMobile
            ? const LogsView(isMobile: true)
            : const LogsView(isMobile: false),
      tools => ToolsView(isMobile: isMobile),
      perapp when c.isAndroid => PerAppView(isMobile: isMobile),
      control || perapp => ControlView(isMobile: isMobile),
    };
  }
}
