import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/features/per_app_proxy.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/adaptive_columns.dart';
import '../../app_scope.dart';
import '../../widgets/adaptive_grid_scroll.dart';
import '../../widgets/common.dart';

part 'per_app_desktop.dart';
part 'per_app_mobile.dart';

const _modes = [
  SegItem(value: 'all', label: '全部应用'),
  SegItem(value: 'whitelist', label: '白名单'),
  SegItem(value: 'blacklist', label: '黑名单'),
];

class PerAppView extends StatelessWidget {
  const PerAppView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final apps = AppScope.read(context).perApp;
    return ListenableBuilder(
      listenable: apps,
      builder: (context, _) => LayoutBuilder(
        builder: (context, bounds) => isMobile
            ? _PerAppMobile(apps: apps, height: bounds.maxHeight)
            : _PerAppDesktop(apps: apps, height: bounds.maxHeight),
      ),
    );
  }
}

class PerAppSaveButton extends StatelessWidget {
  const PerAppSaveButton({
    super.key,
    required this.apps,
    required this.isMobile,
  });

  final PerAppProxy apps;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final enabled = apps.dirty && !apps.saving;
    return Semantics(
      button: true,
      enabled: enabled,
      child: PrimaryButton(
        label: apps.saving ? '保存中' : '保存',
        icon: isMobile || apps.saving ? null : LucideIcons.check,
        height: isMobile ? 28 : SecondaryPageHeader.buttonHeight,
        touchPadding: SecondaryPageHeader.tabletPadding,
        padding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 14),
        textHeight: 1,
        textWeight: isMobile ? FontWeight.w500 : FontWeight.w600,
        enabled: enabled,
        disabledColors: context.cx.isDark
            ? (
                background: const Color(0xff303540),
                foreground: const Color(0xffa6b0c0),
              )
            : (
                background: const Color(0xffdfe4eb),
                foreground: const Color(0xff657184),
              ),
        onTap: () {
          FocusScope.of(context).unfocus();
          apps.save();
        },
      ),
    );
  }
}

Widget _search(BuildContext context, PerAppProxy apps) => CxSearchField(
  value: apps.search,
  hint: '搜索应用或包名...',
  onChanged: AppScope.read(context).searchInput(apps.setSearch, mobile: false),
);

Widget _results(
  BuildContext context,
  PerAppProxy apps,
  Widget Function(List<InstalledApp> matches) buildList,
) {
  final cx = context.cx;
  if (apps.loading && apps.empty) {
    return const SizedBox(
      height: 96,
      child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
    );
  }
  final filtered = apps.matching;
  if (filtered.isEmpty) {
    return GlassCard(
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
    );
  }

  return buildList(filtered);
}

class _AppRow extends StatelessWidget {
  const _AppRow({required this.app, required this.selected});

  final InstalledApp app;
  final bool selected;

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
    return Row(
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
    );
  }
}
