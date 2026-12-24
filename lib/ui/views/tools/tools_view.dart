import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../theme/cx_theme.dart';
import '../../app_scope.dart';
import '../../widgets/common.dart';

class ToolsView extends StatelessWidget {
  const ToolsView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final isDark = c.settings.darkMode;

    Widget section(String title, List<Widget> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(
            title,
            style: context.text(
              size: 11,
              weight: FontWeight.w500,
              color: cx.text3,
            ),
          ),
        ),
        GlassCard.list(
          child: Column(
            children: [
              for (final (index, item) in items.indexed) ...[
                if (index > 0)
                  Divider(height: 1, thickness: 1, color: cx.borderSoft),
                item,
              ],
            ],
          ),
        ),
      ],
    );

    return SingleChildScrollView(
      padding: isMobile
          ? const EdgeInsets.fromLTRB(16, 8, 16, 120)
          : const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          if (!isMobile)
            Text('工具', style: context.text(size: 16, weight: FontWeight.w600)),
          section('观测', [
            _ToolTile(
              icon: cxIconConnections,
              accent: true,
              title: '活跃连接',
              subtitle: '查看实时连接与分流去向',
              onTap: () => c.setTab('connections'),
            ),
            _ToolTile(
              icon: cxIconLogs,
              title: '内核日志',
              subtitle: '查看运行状态与匹配记录',
              onTap: () => c.setTab('logs'),
            ),
          ]),
          section('偏好', [
            if (c.isAndroid)
              ListenableBuilder(
                listenable: c.perApp,
                builder: (_, _) {
                  final mode = c.settings.perApp.mode;
                  final count = c.settings.perApp.selected.length;
                  return _ToolTile(
                    icon: cxIconPerApp,
                    accent: mode != 'all',
                    title: '分应用代理',
                    subtitle: mode == 'all'
                        ? '全部应用按规则分流'
                        : '${mode == 'whitelist' ? '白名单' : '黑名单'} · 已选 $count 个应用',
                    onTap: () => c.setTab('perapp'),
                  );
                },
              ),
            _ToolTile(
              icon: isDark ? LucideIcons.moon : LucideIcons.sun,
              title: '深色模式',
              subtitle: isDark ? '已开启深色主题' : '当前为浅色主题',
              trailing: MacSwitch(
                value: isDark,
                onChanged: (_) => c.toggleTheme(),
              ),
            ),
          ]),
        ],
      ),
    );
  }
}

class _ToolTile extends StatefulWidget {
  const _ToolTile({
    required this.icon,
    this.accent = false,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.trailing,
  }) : assert((onTap == null) != (trailing == null));

  final IconData icon;
  final bool accent;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  State<_ToolTile> createState() => _ToolTileState();
}

class _ToolTileState extends State<_ToolTile> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    const padding = EdgeInsets.symmetric(horizontal: 16, vertical: 14);
    final row = Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: widget.accent ? cx.accentSoft : cx.glassSubtle,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            widget.icon,
            size: 16,
            color: widget.accent ? cx.accent : cx.text2,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: context.text(size: 12, weight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(
                widget.subtitle,
                style: context.text(size: 11, color: cx.text3),
              ),
            ],
          ),
        ),
        widget.trailing ??
            Icon(LucideIcons.chevronRight, size: 16, color: cx.text3),
      ],
    );
    if (widget.onTap == null) return Padding(padding: padding, child: row);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        color: cx.accent.withValues(alpha: _pressed ? 0.05 : 0),
        padding: padding,
        child: row,
      ),
    );
  }
}
