import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../app_scope.dart';
import '../views/profiles/profile_editor_dismissal.dart';
import '../widgets/common.dart';
import 'shell_page.dart';
import 'wide_content.dart';

enum SidebarStyle {
  tablet,
  desktop,
  windows;

  double get width => this == desktop ? 74 : 72;
  double get inset => this == desktop ? 8 : 6;
}

/// Shared by native desktop windows and wide Android windows. Only the
/// desktop host supplies a frame with window controls.
class WideShell extends StatelessWidget {
  const WideShell({
    super.key,
    required this.leading,
    required this.sidebar,
    this.frame,
    this.blur = true,
  });

  final Widget leading;
  final Widget Function(Widget content)? frame;
  final bool blur;
  final SidebarStyle sidebar;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    const content = WideContent();
    Widget pane(Color color, double radius, Widget child) {
      // Tablet backgrounds extend behind both system bars. Only controls
      // and scrollable content need the vertical safe area.
      if (sidebar == SidebarStyle.tablet) {
        child = SafeArea(left: false, right: false, child: child);
      }
      return blur
          ? GlassBlur(color: color, blur: radius, child: child)
          : ColoredBox(color: color, child: child);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: sidebar.width - 1,
          child: pane(
            cx.glassSidebar,
            32,
            _Sidebar(leading: leading, style: sidebar),
          ),
        ),
        Container(width: 1, color: cx.borderSoft),
        Expanded(
          child: pane(cx.glassContent, 22, frame?.call(content) ?? content),
        ),
      ],
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.leading, required this.style});

  final Widget leading;
  final SidebarStyle style;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final selected = ShellPage.fromTab(c.activeTab).wideTab;
    final dark = c.settings.darkMode;
    final tablet = style == SidebarStyle.tablet;
    return Column(
      children: [
        leading,
        Expanded(
          child: SingleChildScrollView(
            primary: false,
            padding: EdgeInsets.symmetric(horizontal: style.inset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                for (final page in ShellPage.wideTabs)
                  _RailItem(
                    page: page,
                    style: style,
                    active: selected == page,
                    onTap: () => selectTab(context, c, page.name),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: tablet
              ? EdgeInsets.zero
              : const EdgeInsets.only(top: 4, bottom: 8),
          child: SoftIconButton(
            tooltip: dark ? '切换为浅色外观' : '切换为深色外观',
            icon: dark ? LucideIcons.sun : LucideIcons.moon,
            size: tablet ? 48 : 28,
            iconSize: tablet ? 16 : 14,
            bg: Colors.transparent,
            onTap: c.toggleTheme,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Tooltip(
            message: 'Mihomo 内核 ${c.coreVersion}',
            child: Text(
              formatMihomoVersion(c.coreVersion),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text(size: 11, color: cx.text3, mono: true),
            ),
          ),
        ),
      ],
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.page,
    required this.style,
    required this.active,
    required this.onTap,
  });

  final ShellPage page;
  final SidebarStyle style;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final textStyle = context.text(
      size: 11,
      weight: active ? FontWeight.w600 : FontWeight.w500,
    );
    final tablet = style == SidebarStyle.tablet;
    final windows = style == SidebarStyle.windows;
    final accent = active && !windows;
    bool highlighted(Set<WidgetState> states) =>
        active ||
        states.contains(WidgetState.hovered) ||
        states.contains(WidgetState.focused);

    // Desktop buttons use the surrounding text metrics and explicit spacing.
    // Material's compact desktop density would otherwise shrink every row.
    final buttonStyle = tablet
        ? TextButton.styleFrom(
            foregroundColor: active ? cx.accent : cx.text2,
            backgroundColor: active ? cx.accentSoft : Colors.transparent,
            minimumSize: const Size(48, 52),
            padding: const EdgeInsets.symmetric(vertical: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          )
        : ButtonStyle(
            textStyle: WidgetStatePropertyAll(
              DefaultTextStyle.of(context).style.merge(textStyle),
            ),
            visualDensity: VisualDensity.standard,
            minimumSize: const WidgetStatePropertyAll(Size(48, 56)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(vertical: 10),
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(windows ? 6 : 12),
              ),
            ),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            backgroundColor: WidgetStateProperty.resolveWith((states) {
              if (accent) return cx.accentSoft;
              return highlighted(states) ? cx.glassSubtle : Colors.transparent;
            }),
            foregroundColor: WidgetStateProperty.resolveWith((states) {
              if (accent) return cx.accent;
              return highlighted(states) ? cx.text1 : cx.text2;
            }),
          );
    final button = TextButton(
      key: ValueKey('rail-${page.name}'),
      onPressed: onTap,
      style: buttonStyle,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(page.icon, size: tablet ? 17 : 16),
          Text(
            page.label,
            textAlign: tablet ? TextAlign.center : TextAlign.start,
            style: tablet
                ? textStyle.copyWith(color: active ? cx.accent : cx.text2)
                : null,
          ),
        ],
      ),
    );

    // Paint the Windows selection mark in the gutter without changing the
    // button's bounds or replacing it when selection moves.
    return Semantics(
      selected: active,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          SizedBox(width: double.infinity, child: button),
          if (windows && active)
            Positioned(
              left: -style.inset,
              top: 18,
              bottom: 18,
              width: 3,
              child: DecoratedBox(
                key: const ValueKey('windows-rail-indicator'),
                decoration: BoxDecoration(
                  color: cx.accent,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
