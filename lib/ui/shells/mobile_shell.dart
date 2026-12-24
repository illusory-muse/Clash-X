import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../app_scope.dart';
import '../views/profiles/profile_editor_dismissal.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/tools/per_app_view.dart';
import '../widgets/app_logo.dart';
import '../widgets/common.dart';
import 'shell_page.dart';
import 'wide_shell.dart';

/// Android owns a single back handler and full-screen editor across window
/// sizes. Only the navigation and page layout change when resizing.
class MobileShell extends StatelessWidget {
  const MobileShell({super.key});

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final profile = c.editingProfile;
    final editor = c.editorSession;
    final editing = profile != null && editor != null;
    final page = ShellPage.fromTab(c.activeTab);
    final compact = usesBottomNavigation(context, c);
    final parent = compact ? page.mobileTab : page.wideTab;
    final subpage = parent != page;
    final widePage = !compact && !editing;
    final Widget content;
    if (editing) {
      content = ProfileEditorView(
        controller: c,
        profile: profile,
        session: editor,
        isMobile: compact,
      );
    } else if (compact) {
      content = _buildCompactContent(context, c, page);
    } else {
      content = MobileListInsets(
        bottom: MediaQuery.viewPaddingOf(context).bottom,
        child: const WideShell(
          sidebar: SidebarStyle.tablet,
          leading: Padding(
            padding: EdgeInsets.only(top: 14, bottom: 16),
            child: AppLogo(size: 28),
          ),
        ),
      );
    }

    final shell = ListenableBuilder(
      // A search can change back handling without rebuilding the whole UI.
      listenable: c.searchListenable ?? c,
      builder: (context, child) {
        final searchOpen = compact && c.mobileSearchOpen;
        return PopScope(
          canPop: !editing && !subpage && !searchOpen && !c.hasSearchText,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (editing) {
              dismissProfileEditor(context, c, editor);
            } else if (searchOpen) {
              c.toggleMobileSearch();
            } else if (c.hasSearchText) {
              c.clearSearch();
            } else if (subpage) {
              c.setTab(parent.name);
            }
          },
          child: child!,
        );
      },
      child: Scaffold(
        backgroundColor: widePage ? Colors.transparent : cx.glassContent,
        // Feeds handle the keyboard inside their results, keeping both
        // the toolbar and navigation fixed. The editor has its own insets.
        resizeToAvoidBottomInset: widePage && !page.isFeed,
        body: CxPageSwitcher(
          pageKey: editor ?? 'shell',
          order: editing ? 100 : 0,
          // Keep each page's insets during the slide to and from the editor.
          child: SafeArea(top: !widePage, bottom: false, child: content),
        ),
      ),
    );
    if (!c.isAndroid) return shell;
    final iconBrightness = cx.isDark ? Brightness.light : Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: iconBrightness,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: iconBrightness,
        systemNavigationBarContrastEnforced: false,
      ),
      child: shell,
    );
  }

  Widget _buildCompactContent(
    BuildContext context,
    AppController c,
    ShellPage page,
  ) {
    // In landscape, switch to the single-row feed toolbar when opening
    // search. Waiting for the keyboard would move the field mid-input.
    final compactSearch =
        c.mobileSearchOpen &&
        MediaQuery.orientationOf(context) == Orientation.landscape &&
        (page.isFeed || MediaQuery.viewInsetsOf(context).bottom > 0.5);
    final header = compactSearch
        ? const SizedBox.shrink()
        : _buildHeader(context, c, page);
    final body = page.content(c, isMobile: true, compactSearch: compactSearch);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bodyBottom = bottomInset + mobileNavigationSpace;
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
                  order: page.index,
                  child: MobileListInsets(bottom: bodyBottom, child: body),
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
            currentTab: page.mobileTab,
            onSelect: (tab) => selectTab(context, c, tab),
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context, AppController c, ShellPage page) {
    final cx = context.cx;
    final proxies = page == ShellPage.proxies;
    final searchTarget = switch (page) {
      ShellPage.proxies when c.profiles.isNotEmpty => '节点',
      ShellPage.connections => '连接',
      ShellPage.logs => '日志',
      _ => null,
    };
    Widget button(
      IconData icon,
      String tooltip,
      VoidCallback? onTap, {
      bool active = false,
      bool danger = false,
    }) => SoftIconButton(
      icon: icon,
      size: 32,
      iconSize: proxies ? 15 : 16,
      radius: 999,
      bg: cx.glassSubtle,
      active: active,
      danger: danger,
      tooltip: tooltip,
      onTap: onTap,
    );

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          if (page.toolSubpage) ...[
            button(
              LucideIcons.chevronLeft,
              '返回',
              () => Navigator.maybePop(context),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                page == ShellPage.control ? 'Clash-X' : page.mobileLabel,
                style: context.text(
                  size: page.toolSubpage ? 16 : 18,
                  weight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
            ),
          ),
          if (page == ShellPage.control) StatusOrb(on: c.running, size: 8),
          if (page == ShellPage.perapp)
            ListenableBuilder(
              listenable: c.perApp,
              builder: (_, _) =>
                  PerAppSaveButton(apps: c.perApp, isMobile: true),
            ),
          if (searchTarget != null) ...[
            button(
              LucideIcons.search,
              '搜索$searchTarget',
              c.toggleMobileSearch,
              active: c.mobileSearchOpen,
            ),
            const SizedBox(width: 6),
            if (proxies)
              ListenableBuilder(
                listenable: c.proxyList,
                builder: (_, _) => button(
                  LucideIcons.arrowUpDown,
                  '按延迟排序',
                  c.toggleProxySort,
                  active: c.proxySortLatency,
                ),
              )
            else
              button(
                LucideIcons.trash2,
                '清空$searchTarget',
                page == ShellPage.logs
                    ? c.logs.clear
                    : c.webReadOnly
                    ? null
                    : c.clearConnections,
                danger: true,
              ),
          ],
        ],
      ),
    );
  }
}

class _MobileBottomNav extends StatelessWidget {
  const _MobileBottomNav({
    super.key,
    required this.currentTab,
    required this.onSelect,
  });

  final ShellPage currentTab;
  final ValueChanged<String> onSelect;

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
              for (final tab in ShellPage.values)
                if (tab.mobileIcon case final icon?)
                  Expanded(
                    child: _NavItem(
                      label: tab.mobileLabel,
                      icon: icon,
                      active: currentTab == tab,
                      onTap: () => onSelect(tab.name),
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
