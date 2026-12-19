import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/profiles_view.dart';
import '../views/proxies_view.dart';
import '../views/tools_view.dart';
import '../widgets/common.dart';

class MobileShell extends StatefulWidget {
  const MobileShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  bool _proxySearchOpen = false;
  bool _connSearchOpen = false;

  void _switchTab(AppController c, String tab) {
    setState(() {
      _proxySearchOpen = false;
      _connSearchOpen = false;
    });
    c.setTab(tab);
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final editing = c.activeTab == 'profiles' && c.editingProfileId != null;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0.5;
    final showNav = !keyboardOpen;
    final currentTab = _currentMobileTab(c);
    final toolSubpage =
        c.activeTab == 'connections' ||
        c.activeTab == 'logs' ||
        c.activeTab == 'perapp';
    final hasSecondaryPage =
        editing || toolSubpage || _proxySearchOpen || _connSearchOpen;

    return PopScope(
      canPop: !hasSecondaryPage,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (editing) {
          c.closeEditor();
          return;
        }
        if (_connSearchOpen) {
          setState(() => _connSearchOpen = false);
          c.setConnSearch('');
          return;
        }
        if (_proxySearchOpen) {
          setState(() => _proxySearchOpen = false);
          c.setProxySearch('');
          return;
        }
        if (toolSubpage) c.setTab('tools');
      },
      child: Scaffold(
        backgroundColor: cx.glassContent,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          bottom: false,
          child: CxPageSwitcher(
            pageKey: editing
                ? 'editor:${c.editingProfileId}|${c.editingOverride}'
                : 'shell',
            order: editing ? 100 : 0,
            child: editing
                ? _buildBody(context, c)
                : _buildShellContent(context, c, currentTab, showNav),
          ),
        ),
      ),
    );
  }

  Widget _buildShellContent(
    BuildContext context,
    AppController c,
    String currentTab,
    bool showNav,
  ) {
    final header = _buildHeader(context, c);
    final body = _buildBody(context, c);
    final navBottom = 12 + MediaQuery.paddingOf(context).bottom;
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.only(bottom: showNav ? 84 + navBottom - 12 : 0),
            child: Column(
              children: [
                header,
                Expanded(
                  child: CxPageSwitcher(
                    pageKey: c.activeTab,
                    order: _mobilePageOrder(c),
                    child: body,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (showNav)
          Positioned(
            left: 14,
            right: 14,
            bottom: navBottom,
            child: _MobileBottomNav(
              currentTab: currentTab,
              onSelect: (tab) => _switchTab(c, tab),
            ),
          ),
      ],
    );
  }

  static const _pageOrder = [
    'control',
    'proxies',
    'profiles',
    'tools',
    'connections',
    'logs',
    'perapp',
  ];

  int _mobilePageOrder(AppController c) {
    if (c.activeTab == 'profiles' && c.editingProfileId != null) return 10;
    final idx = _pageOrder.indexOf(c.activeTab);
    return idx < 0 ? 0 : idx;
  }

  String _currentMobileTab(AppController c) {
    final tab = c.activeTab;
    if (tab == 'control' || tab == 'proxies' || tab == 'profiles') return tab;
    return 'tools';
  }

  Widget _buildHeader(BuildContext context, AppController c) {
    final cx = context.cx;
    final tab = c.activeTab;
    Widget title(String text, {double size = 18}) => Text(
      text,
      style: context.text(
        size: size,
        weight: FontWeight.w700,
        letterSpacing: -0.3,
      ),
    );

    if (tab == 'connections' || tab == 'logs' || tab == 'perapp') {
      final titleText = tab == 'connections'
          ? '活跃连接'
          : tab == 'logs'
          ? '内核日志'
          : '分应用代理';
      return Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            SoftIconButton(
              icon: LucideIcons.chevronLeft,
              size: 32,
              iconSize: 16,
              radius: 999,
              bg: cx.glassSubtle,
              onTap: () => c.setTab('tools'),
            ),
            const SizedBox(width: 8),
            Expanded(child: title(titleText, size: 16)),
            if (tab == 'connections') ...[
              SoftIconButton(
                icon: LucideIcons.search,
                size: 32,
                iconSize: 15,
                radius: 999,
                bg: cx.glassSubtle,
                active: _connSearchOpen,
                tooltip: '搜索',
                onTap: () {
                  setState(() {
                    _connSearchOpen = !_connSearchOpen;
                    if (!_connSearchOpen) c.setConnSearch('');
                  });
                },
              ),
              const SizedBox(width: 6),
              SoftIconButton(
                icon: LucideIcons.trash2,
                size: 32,
                iconSize: 15,
                radius: 999,
                bg: cx.glassSubtle,
                tooltip: '清空连接',
                danger: true,
                onTap: c.clearConnections,
              ),
            ] else if (tab == 'logs') ...[
              SoftIconButton(
                icon: c.logPaused ? LucideIcons.play : LucideIcons.pause,
                size: 32,
                iconSize: 15,
                radius: 999,
                bg: cx.glassSubtle,
                active: c.logPaused,
                tooltip: c.logPaused ? '继续' : '暂停',
                onTap: c.toggleLogPause,
              ),
              const SizedBox(width: 6),
              SoftIconButton(
                icon: LucideIcons.trash2,
                size: 32,
                iconSize: 15,
                radius: 999,
                bg: cx.glassSubtle,
                tooltip: '清空日志',
                danger: true,
                onTap: c.clearLogs,
              ),
            ],
          ],
        ),
      );
    }

    if (tab == 'proxies') {
      return Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            title('节点'),
            const Spacer(),
            if (c.profiles.isNotEmpty) ...[
              SoftIconButton(
                icon: LucideIcons.search,
                size: 32,
                iconSize: 15,
                radius: 999,
                bg: cx.glassSubtle,
                active: _proxySearchOpen,
                tooltip: '搜索节点',
                onTap: () {
                  setState(() {
                    _proxySearchOpen = !_proxySearchOpen;
                    if (!_proxySearchOpen) c.setProxySearch('');
                  });
                },
              ),
              const SizedBox(width: 6),
              SoftIconButton(
                icon: LucideIcons.arrowUpDown,
                size: 32,
                iconSize: 15,
                radius: 999,
                bg: cx.glassSubtle,
                active: c.proxySortLatency,
                tooltip: '按延迟排序',
                onTap: c.toggleProxySort,
              ),
            ],
          ],
        ),
      );
    }

    if (tab == 'profiles') {
      return Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: title('配置'),
      );
    }

    if (tab == 'tools') {
      return Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.centerLeft,
        child: title('工具'),
      );
    }

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          title('Clash-X'),
          const Spacer(),
          StatusOrb(on: c.running, size: 8),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, AppController c) {
    switch (c.activeTab) {
      case 'proxies':
        return ProxiesView(
          isMobile: true,
          showMobileSearch: _proxySearchOpen,
          onCloseMobileSearch: () => setState(() {
            _proxySearchOpen = false;
            c.setProxySearch('');
          }),
        );
      case 'profiles':
        final editingId = c.editingProfileId;
        if (editingId != null && c.profiles.isNotEmpty) {
          final profile = c.profiles.firstWhere(
            (p) => p.id == editingId,
            orElse: () => c.profiles.first,
          );
          return ProfileEditorView(
            key: ValueKey('${profile.id}_${c.editingOverride}'),
            controller: c,
            profile: profile,
            isOverride: c.editingOverride,
            isMobile: true,
          );
        }
        return const ProfilesView(isMobile: true);
      case 'connections':
        return ConnectionsView(
          isMobile: true,
          showMobileSearch: _connSearchOpen,
          onCloseMobileSearch: () => setState(() {
            _connSearchOpen = false;
            c.setConnSearch('');
          }),
        );
      case 'logs':
        return const LogsView(isMobile: true);
      case 'perapp':
        return const MobilePerAppView();
      case 'tools':
        return const MobileToolsView();
      case 'control':
      default:
        return ControlView(controller: c, isMobile: true);
    }
  }
}

class _MobileBottomNav extends StatelessWidget {
  const _MobileBottomNav({required this.currentTab, required this.onSelect});

  final String currentTab;
  final ValueChanged<String> onSelect;

  static const _tabs = [
    ('control', '首页', cxIconHome),
    ('proxies', '节点', cxIconProxies),
    ('profiles', '配置', cxIconProfiles),
    ('tools', '工具', cxIconTools),
  ];

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: cx.isDark ? 0.45 : 0.12),
            blurRadius: 22,
            spreadRadius: -4,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: GlassBlur(
        color: cx.glassTopbar,
        blur: 26,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: cx.borderSoft),
          ),
          child: Row(
            children: [
              for (final tab in _tabs)
                Expanded(
                  child: _NavItem(
                    label: tab.$2,
                    icon: tab.$3,
                    active: currentTab == tab.$1,
                    onTap: () => onSelect(tab.$1),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: active ? cx.accentSoft : cx.accentSoft.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: active ? cx.accent : cx.text3),
            const SizedBox(height: 3),
            Text(
              label,
              style: context.text(
                size: 10,
                weight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? cx.accent : cx.text3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
