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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isMobile ? '暂无配置' : '暂无配置文件',
                    style: context.text(size: 12, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isMobile ? '添加订阅或本地文件后启动' : '添加订阅链接或导入本地文件即可开始使用',
                    style: context.text(size: 11, color: cx.text3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            PrimaryButton(
              label: isMobile ? '添加' : '添加配置',
              icon: isMobile ? null : LucideIcons.plus,
              height: isMobile ? 30 : 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onTap: () => showAddProfileModal(context, c),
            ),
          ],
        ),
      );
    }
    final nodes = math.max(p.nodeCount, c.leafNodeCount);
    final updating = c.updatingProfiles.contains(p.id);
    final subtitle = isMobile
        ? '$nodes 个节点 · ${formatRelativeTime(p.updatedAt)}'
        : '$nodes 个节点 · 更新于 ${formatRelativeTime(p.updatedAt)}';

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
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Text(subtitle, style: context.text(size: 11, color: cx.text3)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (p.isSubscription && isMobile)
            SoftIconButton(
              icon: LucideIcons.refreshCw,
              size: 32,
              iconSize: 14,
              radius: 999,
              bg: cx.glassSubtle,
              tooltip: '更新订阅',
              onTap: updating ? null : () => c.updateProfile(p.id),
            )
          else if (p.isSubscription)
            SoftButton(
              label: updating ? '更新中' : '更新',
              icon: LucideIcons.refreshCw,
              bg: cx.glassSubtle,
              border: false,
              height: 32,
              onTap: updating ? null : () => c.updateProfile(p.id),
            ),
        ],
      ),
    );
  }
}
