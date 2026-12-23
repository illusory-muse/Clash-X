import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';
import '../../../state/features/per_app_proxy.dart';
import '../../app_scope.dart';
import '../../widgets/common.dart';

class PerAppView extends StatelessWidget {
  const PerAppView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final apps = AppScope.read(context).perApp;
    return ListenableBuilder(
      listenable: apps,
      builder: (context, _) => LayoutBuilder(
        builder: (context, bounds) =>
            _picker(context, apps, short: bounds.maxHeight < 320),
      ),
    );
  }

  Widget _picker(
    BuildContext context,
    PerAppProxy apps, {
    required bool short,
  }) {
    final cx = context.cx;
    final c = AppScope.read(context);
    final mode = apps.mode;
    late final filtered = apps.matching;
    final selected = apps.selected;
    final desc = switch (mode) {
      'all' => '所有应用均按当前出站规则分流',
      'whitelist' => '仅以下勾选的 ${selected.length} 个应用走代理',
      _ => '以下勾选的 ${selected.length} 个应用绕过代理',
    };

    // A floating or split-screen window can have very little height once
    // the keyboard opens. Keep the search and results reachable together.
    final padding = isMobile || short
        ? const EdgeInsets.fromLTRB(16, 4, 16, 12)
        : const EdgeInsets.all(20);
    final modes = AppleSegmented<String>(
      value: mode,
      height: isMobile || short ? 34 : 48,
      onChanged: apps.setMode,
      items: const [
        SegItem(value: 'all', label: '全部应用'),
        SegItem(value: 'whitelist', label: '白名单'),
        SegItem(value: 'blacklist', label: '黑名单'),
      ],
    );
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isMobile)
            Row(
              spacing: 12,
              children: [
                SoftIconButton(
                  icon: LucideIcons.chevronLeft,
                  tooltip: '返回',
                  size: 48,
                  iconSize: 20,
                  radius: 24,
                  onTap: () => Navigator.maybePop(context),
                ),
                Expanded(
                  child: short
                      ? modes
                      : Text(
                          '分应用代理',
                          style: context.text(
                            size: 16,
                            weight: FontWeight.w600,
                          ),
                        ),
                ),
              ],
            ),
          if (!isMobile && !short) const SizedBox(height: 12),
          if (isMobile || !short) modes,
          if (!short) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(desc, style: context.text(size: 11, color: cx.text3)),
            ),
          ],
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
              value: apps.search,
              hint: '搜索应用或包名...',
              onChanged: c.searchInput(apps.setSearch, mobile: false),
            ),
            const SizedBox(height: 12),
            if (apps.loading && apps.empty)
              const Flexible(
                child: SizedBox(
                  height: 96,
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (filtered.isEmpty)
              Flexible(
                child: GlassCard(
                  padding: EdgeInsets.zero,
                  child: SizedBox(
                    height: 84,
                    child: Center(
                      child: Text(
                        apps.empty ? '没有获取到已安装应用' : '无匹配应用',
                        style: context.text(size: 12, color: cx.text3),
                      ),
                    ),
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
                    itemBuilder: (context, i) {
                      final app = filtered[i];
                      return _AppRow(
                        app: app,
                        selected: selected.contains(app.packageName),
                        first: i == 0,
                        onTap: () => apps.toggle(app.packageName),
                      );
                    },
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    required this.app,
    required this.selected,
    required this.first,
    required this.onTap,
  });

  final InstalledApp app;
  final bool selected;
  final bool first;
  final VoidCallback onTap;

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

  (Color, Color) get _tint {
    var hash = 0;
    for (final code in app.packageName.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    return _tints[hash % _tints.length];
  }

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
    late final tint = _tint;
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
