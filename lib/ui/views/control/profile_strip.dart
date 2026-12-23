part of '../control_view.dart';

class _ProfileStrip extends StatelessWidget {
  const _ProfileStrip({required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final p = c.activeProfileOrNull;
    if (p == null) {
      return GlassCard(
        padding: isMobile
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10)
            : const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: cx.glassSubtle,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(LucideIcons.filePlus2, size: 16, color: cx.text3),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '暂无配置',
                style: context.text(
                  size: 12,
                  weight: FontWeight.w600,
                  height: 16 / 12,
                ),
              ),
            ),
            const SizedBox(width: 12),
            PrimaryButton(
              label: isMobile ? '添加' : '添加配置',
              icon: isMobile ? null : LucideIcons.plus,
              height: 28,
              padding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 14),
              iconGap: 4,
              textWeight: FontWeight.w500,
              textHeight: 16 / 12,
              onTap: () => showAddProfileModal(context, c),
            ),
          ],
        ),
      );
    }
    final summary = c.profileNodeSummary(p);
    final updating = c.updatingProfiles.contains(p.id);
    final subtitle = formatProfileSummary(
      summary.nodes,
      p.updatedAt,
      loading: summary.loading,
    );

    return GlassCard(
      padding: isMobile
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10)
          : const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: cx.accentSoft,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(LucideIcons.fileCode2, size: 16, color: cx.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: 12,
                    weight: FontWeight.w600,
                    height: 16 / 12,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(size: 11, color: cx.text3, height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (p.isSubscription && isMobile)
            SoftIconButton(
              icon: LucideIcons.refreshCw,
              size: 32,
              iconSize: 14,
              radius: 999,
              bg: cx.glassSubtle,
              tooltip: '更新订阅',
              onTap: updating || c.webReadOnly
                  ? null
                  : () => c.updateProfile(p.id),
            )
          else if (p.isSubscription)
            SoftButton(
              label: updating ? '更新中' : '更新',
              icon: LucideIcons.refreshCw,
              bg: cx.glassSubtle,
              border: false,
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              iconGap: 4,
              textWeight: FontWeight.w400,
              textHeight: 16 / 12,
              onTap: updating || c.webReadOnly
                  ? null
                  : () => c.updateProfile(p.id),
            ),
        ],
      ),
    );
  }
}
