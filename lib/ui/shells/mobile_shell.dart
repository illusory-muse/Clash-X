import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../app_scope.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/profiles_view.dart';
import '../views/proxies_view.dart';
import '../views/tools_view.dart';
import '../widgets/common.dart';

class MobileShell extends StatelessWidget {
  const MobileShell({super.key});

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final profile = c.editingProfile;
    final editing = profile != null;
    final currentTab = _currentMobileTab(c);
    final toolSubpage =
        c.activeTab == 'connections' ||
        c.activeTab == 'logs' ||
        c.activeTab == 'perapp';
    final hasSecondaryPage = editing || toolSubpage || c.mobileSearchOpen;

    return PopScope(
      canPop: !hasSecondaryPage,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (editing) {
          c.closeEditor();
          return;
        }
        if (c.mobileSearchOpen) {
          c.toggleMobileSearch();
          return;
        }
        if (toolSubpage) c.setTab('tools');
      },
      child: Scaffold(
        backgroundColor: cx.glassContent,
        // Full-height pages keep FABs and bottom bars anchored while the
        // keyboard overlays them. Focused editors and lists add the inset
        // where their content must stay reachable.
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          bottom: false,
          child: CxPageSwitcher(
            pageKey: c.editorSession ?? 'shell',
            order: editing ? 100 : 0,
            child: editing
                ? ProfileEditorView(
                    controller: c,
                    profile: profile,
                    session: c.editorSession!,
                    isMobile: true,
                  )
                : _buildShellContent(context, c, currentTab),
          ),
        ),
      ),
    );
  }

  Widget _buildShellContent(
    BuildContext context,
    AppController c,
    String currentTab,
  ) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0.5;
    final compactSearch =
        keyboardOpen &&
        c.mobileSearchOpen &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final header = compactSearch
        ? const SizedBox.shrink()
        : _buildHeader(context, c);
    final body = _buildBody(context, c, compactSearch);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bodyBottom = bottomInset + 84;
    // Feed and app lists sit inside cards with additional bottom margins.
    final listMargin = switch (c.activeTab) {
      'logs' || 'connections' => 8.0,
      'perapp' => 12.0,
      _ => 0.0,
    };
    return Stack(
      children: [
        Positioned.fill(
          bottom: bodyBottom,
          child: Column(
            children: [
              header,
              Expanded(
                child: CxPageSwitcher(
                  pageKey: c.activeTab,
                  order: _mobilePageOrder(c),
                  child: MobileListInsets(
                    bottom: bodyBottom + listMargin,
                    child: body,
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: 14,
          right: 14,
          bottom: bottomInset + 12,
          child: _MobileBottomNav(
            key: const ValueKey('mobile-bottom-nav'),
            currentTab: currentTab,
            onSelect: c.setTab,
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
              tooltip: '返回',
              onTap: () => c.setTab('tools'),
            ),
            const SizedBox(width: 8),
            Expanded(child: title(titleText, size: 16)),
            if (tab == 'connections' || tab == 'logs') ...[
              SoftIconButton(
                icon: LucideIcons.search,
                size: 32,
                iconSize: 16,
                radius: 999,
                bg: cx.glassSubtle,
                active: c.mobileSearchOpen,
                tooltip: tab == 'logs' ? '搜索日志' : '搜索连接',
                onTap: c.toggleMobileSearch,
              ),
              const SizedBox(width: 6),
              SoftIconButton(
                icon: LucideIcons.trash2,
                size: 32,
                iconSize: 16,
                radius: 999,
                bg: cx.glassSubtle,
                tooltip: tab == 'logs' ? '清空日志' : '清空连接',
                danger: true,
                onTap: tab == 'logs' ? c.logs.clear : c.clearConnections,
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
                active: c.mobileSearchOpen,
                tooltip: '搜索节点',
                onTap: c.toggleMobileSearch,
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

  Widget _buildBody(BuildContext context, AppController c, bool compactSearch) {
    final closeSearch = c.mobileSearchOpen ? c.toggleMobileSearch : null;
    switch (c.activeTab) {
      case 'proxies':
        return ProxiesView(
          isMobile: true,
          onCloseMobileSearch: closeSearch,
          compactSearch: compactSearch,
        );
      case 'profiles':
        return const ProfilesView(isMobile: true);
      case 'connections':
        return ConnectionsView(
          isMobile: true,
          onCloseMobileSearch: closeSearch,
        );
      case 'logs':
        return closeSearch == null
            ? const LogsView(isMobile: true)
            : LogsView(isMobile: true, onCloseMobileSearch: closeSearch);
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
  const _MobileBottomNav({
    super.key,
    required this.currentTab,
    required this.onSelect,
  });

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
        borderRadius: BorderRadius.circular(16),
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
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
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
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(
          color: active ? cx.accentSoft : cx.accentSoft.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: active ? cx.accent : cx.text3),
            const SizedBox(height: 2),
            Text(
              label,
              style: context.text(
                size: 11,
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
