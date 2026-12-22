import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../theme/cx_theme.dart';
import '../widgets/common.dart';
import '../app_scope.dart';

class MobileToolsView extends StatelessWidget {
  const MobileToolsView({super.key});

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final selectedApps = c.settings.perAppSelected.length;
    final isDark = c.settings.darkMode;
    final mode = c.settings.effectivePerAppMode;
    final perAppSubtitle = mode == 'all'
        ? '全部应用按规则分流'
        : '${mode == 'whitelist' ? '白名单' : '黑名单'} · 已选 $selectedApps 个应用';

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
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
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
            _ToolTile(
              icon: cxIconTools,
              accent: mode != 'all',
              title: '分应用代理',
              subtitle: perAppSubtitle,
              onTap: () => c.setTab('perapp'),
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

class MobilePerAppView extends StatefulWidget {
  const MobilePerAppView({super.key});

  @override
  State<MobilePerAppView> createState() => _MobilePerAppViewState();
}

class _MobilePerAppViewState extends State<MobilePerAppView> {
  String _search = '';

  static const _tints = [
    (Color(0x1F3B82F6), Color(0xFF2563EB)),
    (Color(0x240EA5E9), Color(0xFF0284C7)),
    (Color(0x1FEF4444), Color(0xFFDC2626)),
    (Color(0x240F766E), Color(0xFF0F766E)),
    (Color(0x2410B981), Color(0xFF059669)),
    (Color(0x1FEC4899), Color(0xFFDB2777)),
    (Color(0x1F007AFF), Color(0xFF007AFF)),
    (Color(0x1FE11D48), Color(0xFFE11D48)),
    (Color(0x1F8B5CF6), Color(0xFF7C3AED)),
    (Color(0x1FF59E0B), Color(0xFFD97706)),
  ];

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final mode = c.settings.effectivePerAppMode;
    final q = _search.trim().toLowerCase();
    final filtered = q.isEmpty
        ? c.installedApps
        : c.installedApps
              .where(
                (a) =>
                    a.name.toLowerCase().contains(q) ||
                    a.packageName.toLowerCase().contains(q),
              )
              .toList();
    final selected = c.settings.perAppSelected.toSet();
    final selectedCount = selected.length;
    final desc = mode == 'all'
        ? '所有应用均按当前出站规则分流'
        : mode == 'whitelist'
        ? '仅以下勾选的 $selectedCount 个应用走代理'
        : '以下勾选的 $selectedCount 个应用绕过代理';

    const padding = EdgeInsets.fromLTRB(16, 4, 16, 12);
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppleSegmented<String>(
            value: mode,
            height: 34,
            onChanged: c.setPerAppMode,
            items: const [
              SegItem(value: 'all', label: '全部应用'),
              SegItem(value: 'whitelist', label: '白名单'),
              SegItem(value: 'blacklist', label: '黑名单'),
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(desc, style: context.text(size: 11, color: cx.text3)),
          ),
          const SizedBox(height: 12),
          if (mode == 'all')
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: GlassCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 40,
                  ),
                  child: Column(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: cx.glassSubtle,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(
                          LucideIcons.layers,
                          size: 20,
                          color: cx.text3,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '当前为全局接管',
                        style: context.text(size: 12, weight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '切换到「白名单」或「黑名单」即可单独指定应用。',
                        textAlign: TextAlign.center,
                        style: context.text(
                          size: 11,
                          color: cx.text3,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else ...[
            CxSearchField(
              value: _search,
              hint: '搜索应用或包名...',
              onChanged: (v) => setState(() => _search = v),
            ),
            const SizedBox(height: 12),
            if (c.appsLoading && c.installedApps.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (filtered.isEmpty)
              GlassCard(
                padding: const EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    c.installedApps.isEmpty ? '没有获取到已安装应用' : '无匹配应用',
                    style: context.text(size: 12, color: cx.text3),
                  ),
                ),
              )
            else
              Flexible(
                fit: FlexFit.loose,
                child: GlassCard.list(
                  child: ListView.builder(
                    shrinkWrap: true,
                    primary: false,
                    padding: EdgeInsets.only(
                      bottom: mobileKeyboardInset(
                        context,
                        pageMargin: padding.bottom,
                      ),
                    ),
                    physics: const ClampingScrollPhysics(),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) => _AppRow(
                      app: filtered[i],
                      selected: selected.contains(filtered[i].packageName),
                      tint: _tintFor(filtered[i].packageName),
                      first: i == 0,
                      onTap: () => c.togglePerApp(filtered[i].packageName),
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  (Color, Color) _tintFor(String pkg) {
    var hash = 0;
    for (final code in pkg.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    return _tints[hash % _tints.length];
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    required this.app,
    required this.selected,
    required this.tint,
    required this.first,
    required this.onTap,
  });

  final InstalledApp app;
  final bool selected;
  final (Color, Color) tint;
  final bool first;
  final VoidCallback onTap;

  String get _tag {
    final name = app.name.trim();
    if (name.isEmpty) return '?';
    if (RegExp(r'^[A-Za-z]').hasMatch(name)) {
      final parts = name.split(RegExp(r'\s+'));
      if (parts.length >= 2) {
        return '${parts[0].characters.first}${parts[1].characters.first}'
            .toUpperCase();
      }
      return name.characters.take(2).toString().toUpperCase();
    }
    return name.characters.first;
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: first ? null : Border(top: BorderSide(color: cx.borderSoft)),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: app.iconBytes == null ? tint.$1 : cx.glassSubtle,
                borderRadius: BorderRadius.circular(11),
              ),
              child: app.iconBytes == null
                  ? Text(
                      _tag,
                      style: context.text(
                        size: 11,
                        weight: FontWeight.w700,
                        mono: true,
                        color: tint.$2,
                      ),
                    )
                  : Image.memory(
                      app.iconBytes!,
                      width: 36,
                      height: 36,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.medium,
                      errorBuilder: (_, _, _) =>
                          Icon(LucideIcons.box, size: 18, color: cx.text3),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    app.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(size: 13, weight: FontWeight.w500),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    app.packageName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(size: 11, color: cx.text3, mono: true),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: selected ? cx.accent : cx.accent.withValues(alpha: 0),
                shape: BoxShape.circle,
                border: selected
                    ? null
                    : Border.all(color: cx.borderStrong, width: 1.5),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: cx.accentGlow,
                          blurRadius: 6,
                          spreadRadius: -1,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: selected
                  ? const Icon(LucideIcons.check, size: 12, color: Colors.white)
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
