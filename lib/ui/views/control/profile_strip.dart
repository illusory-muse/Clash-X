part of 'control_view.dart';

class _ProfileStrip extends StatelessWidget {
  const _ProfileStrip({required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final p = c.activeProfileOrNull;
    const actionHeight = 28.0;
    final touchPadding = c.isAndroid && !isMobile
        ? (kMinInteractiveDimension - actionHeight) / 2
        : 0.0;
    final String? subtitle;
    if (p == null) {
      subtitle = null;
    } else {
      final summary = c.profileNodeSummary(p);
      subtitle = formatProfileSummary(
        summary.nodes,
        p.updatedAt,
        loading: summary.loading,
      );
    }
    final onUpdate = p != null && c.canUpdateProfile(p)
        ? () => c.updateProfile(p.id)
        : null;

    return GlassCard(
      padding: isMobile
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10)
          : EdgeInsets.symmetric(horizontal: 14, vertical: 14 - touchPadding),
      child: Row(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(vertical: touchPadding),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: p == null ? cx.glassSubtle : cx.accentSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                p == null ? LucideIcons.filePlus2 : LucideIcons.fileCode2,
                size: 16,
                color: p == null ? cx.text3 : cx.accent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: touchPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: [
                  Text(
                    p?.name ?? '暂无配置',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(
                      size: 12,
                      weight: FontWeight.w600,
                      height: 16 / 12,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text(
                        size: 11,
                        color: cx.text3,
                        height: 1.5,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (p == null)
            PrimaryButton(
              label: isMobile ? '添加' : '添加配置',
              icon: isMobile ? null : LucideIcons.plus,
              height: actionHeight,
              touchPadding: touchPadding,
              padding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 14),
              iconGap: 4,
              textWeight: FontWeight.w500,
              textHeight: 16 / 12,
              onTap: () => showAddProfileModal(context, c),
            )
          else if (p.isSubscription && isMobile)
            SoftIconButton(
              icon: LucideIcons.refreshCw,
              size: 32,
              iconSize: 14,
              radius: 999,
              bg: cx.glassSubtle,
              tooltip: '更新订阅',
              onTap: onUpdate,
            )
          else if (p.isSubscription)
            SoftButton(
              label: c.updatingProfiles.contains(p.id) ? '更新中' : '更新',
              icon: LucideIcons.refreshCw,
              bg: cx.glassSubtle,
              border: false,
              height: actionHeight,
              touchPadding: touchPadding,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              iconGap: 4,
              textWeight: FontWeight.w400,
              textHeight: 16 / 12,
              onTap: onUpdate,
            ),
        ],
      ),
    );
  }
}
