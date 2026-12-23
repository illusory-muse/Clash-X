import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../app_scope.dart';
import '../views/profiles/profile_editor_dismissal.dart';
import '../widgets/common.dart';
import 'shell_page.dart';
import 'wide_content.dart';

/// Shared by native desktop windows and wide Android windows. Only the
/// desktop host supplies a frame with window controls.
class WideShell extends StatelessWidget {
  const WideShell({
    super.key,
    required this.leading,
    this.frame,
    this.blur = true,
    this.windowsRail = false,
  });

  final Widget leading;
  final Widget Function(Widget content)? frame;
  final bool blur;
  final bool windowsRail;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    const content = WideContent();
    Widget pane(Color color, double radius, Widget child) => blur
        ? GlassBlur(color: color, blur: radius, child: child)
        : ColoredBox(color: color, child: child);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 71,
          child: pane(
            cx.glassSidebar,
            32,
            _Sidebar(leading: leading, windows: windowsRail),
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
  const _Sidebar({required this.leading, required this.windows});

  final Widget leading;
  final bool windows;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final dark = c.settings.darkMode;
    return Column(
      children: [
        leading,
        Expanded(
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                for (final page in ShellPage.destinations(c))
                  _RailItem(
                    page: page,
                    windows: windows,
                    active: c.activeTab == page.name,
                    onTap: () => selectTab(context, c, page.name),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: windows
              ? const EdgeInsets.only(top: 4, bottom: 8)
              : EdgeInsets.zero,
          child: SoftIconButton(
            tooltip: dark ? '切换为浅色外观' : '切换为深色外观',
            icon: dark ? LucideIcons.sun : LucideIcons.moon,
            size: windows ? 28 : 48,
            iconSize: windows ? 14 : 16,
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
    required this.windows,
    required this.active,
    required this.onTap,
  });

  final ShellPage page;
  final bool windows;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final textStyle = context.text(
      size: 11,
      weight: active ? FontWeight.w600 : FontWeight.w500,
    );
    final color = active ? cx.accent : cx.text2;
    final style = TextButton.styleFrom(
      foregroundColor: color,
      backgroundColor: active ? cx.accentSoft : Colors.transparent,
      minimumSize: Size(48, windows ? 56 : 52),
      padding: EdgeInsets.symmetric(vertical: windows ? 10 : 8),
      visualDensity: windows ? VisualDensity.standard : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(windows ? 6 : 12),
      ),
    );
    bool highlighted(Set<WidgetState> states) =>
        active ||
        states.contains(WidgetState.hovered) ||
        states.contains(WidgetState.focused);

    final button = TextButton(
      key: ValueKey('rail-${page.name}'),
      onPressed: onTap,
      style: windows
          ? style.copyWith(
              textStyle: WidgetStatePropertyAll(
                DefaultTextStyle.of(context).style.merge(textStyle),
              ),
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) =>
                    highlighted(states) ? cx.glassSubtle : Colors.transparent,
              ),
              foregroundColor: WidgetStateProperty.resolveWith(
                (states) => highlighted(states) ? cx.text1 : cx.text2,
              ),
            )
          : style,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(page.icon, size: windows ? 16 : 17),
          Text(
            page.label,
            textAlign: windows ? TextAlign.start : TextAlign.center,
            style: windows ? null : textStyle.copyWith(color: color),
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
              left: -6,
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
