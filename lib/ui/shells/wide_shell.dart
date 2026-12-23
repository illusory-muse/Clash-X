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
  });

  final Widget leading;
  final Widget Function(Widget content)? frame;
  final bool blur;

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
          child: pane(cx.glassSidebar, 32, _Sidebar(leading: leading)),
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
  const _Sidebar({required this.leading});

  final Widget leading;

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
                    active: c.activeTab == page.name,
                    onTap: () => selectTab(context, c, page.name),
                  ),
              ],
            ),
          ),
        ),
        SoftIconButton(
          tooltip: dark ? '切换为浅色外观' : '切换为深色外观',
          icon: dark ? LucideIcons.sun : LucideIcons.moon,
          size: 48,
          iconSize: 16,
          bg: Colors.transparent,
          onTap: c.toggleTheme,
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
    required this.active,
    required this.onTap,
  });

  final ShellPage page;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final color = active ? cx.accent : cx.text2;
    return Semantics(
      selected: active,
      child: TextButton(
        key: ValueKey('rail-${page.name}'),
        onPressed: onTap,
        style: TextButton.styleFrom(
          backgroundColor: active ? cx.accentSoft : Colors.transparent,
          foregroundColor: color,
          minimumSize: const Size(48, 52),
          padding: const EdgeInsets.symmetric(vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            Icon(page.icon, size: 17, color: color),
            Text(
              page.label,
              textAlign: TextAlign.center,
              style: context.text(
                size: 11,
                weight: active ? FontWeight.w600 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
