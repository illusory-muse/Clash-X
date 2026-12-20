import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/feed_toolbar.dart';
import '../app_scope.dart';

class ConnectionsView extends StatelessWidget {
  const ConnectionsView({
    super.key,
    required this.isMobile,
    this.onCloseMobileSearch,
  });

  final bool isMobile;
  final VoidCallback? onCloseMobileSearch;

  List<SegItem<String>> _filters(int total) => [
    SegItem(value: 'all', label: isMobile ? '全部 $total' : '全部 ($total)'),
    for (final route in ConnectionRoute.values)
      SegItem(value: route.name, label: route.label),
  ];

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final feed = c.connections;
    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) {
        final list = feed.visible;
        return Padding(
          padding: isMobile
              ? const EdgeInsets.fromLTRB(16, 4, 16, 8)
              : const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: isMobile ? 12 : 14,
            children: [
              FeedToolbar(
                isMobile: isMobile,
                filters: _filters(feed.count.value),
                filter: feed.filter,
                onFilter: feed.setFilter,
                search: feed.search,
                hint: isMobile ? '筛选域名或应用' : '搜索域名、进程或节点',
                onSearch: c.searchInput(feed.setSearch, mobile: isMobile),
                onClear: c.clearConnections,
                onCloseMobileSearch: onCloseMobileSearch,
              ),
              Expanded(
                child: GlassCard(
                  padding: EdgeInsets.zero,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(15),
                    child: list.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Text(
                                c.running ? '暂无活跃连接' : '内核未运行',
                                style: context.text(size: 12, color: cx.text3),
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: EdgeInsets.only(
                              bottom: isMobile
                                  ? mobileKeyboardInset(context)
                                  : 0,
                            ),
                            itemCount: list.length,
                            separatorBuilder: (_, __) => Divider(
                              height: 1,
                              thickness: 1,
                              color: cx.borderSoft,
                            ),
                            itemBuilder: (context, index) {
                              final item = list[index];
                              void close() => c.closeConnection(item);
                              return KeyedSubtree(
                                key: ValueKey(item.id),
                                child: isMobile
                                    ? _MobileConnRow(item: item, onClose: close)
                                    : _DesktopConnRow(
                                        item: item,
                                        onClose: close,
                                      ),
                              );
                            },
                          ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _NetworkBadge extends StatelessWidget {
  const _NetworkBadge({required this.network});
  final String network;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: cx.glassSubtle,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        network,
        style: context.text(
          size: 11,
          weight: FontWeight.w600,
          mono: true,
          color: cx.text2,
        ),
      ),
    );
  }
}

class _ChainBadge extends StatelessWidget {
  const _ChainBadge({required this.item, this.compact = false});
  final ConnectionItem item;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final (fg, bg) = switch (item.route) {
      ConnectionRoute.proxy => (cx.accent, cx.accentSoft),
      ConnectionRoute.direct => (cx.text2, cx.glassSubtle),
    };
    final label = Text(
      item.chain,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.text(size: 11, weight: FontWeight.w500, color: fg),
    );
    if (compact) return Flexible(child: label);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: label,
    );
  }
}

class _DesktopConnRow extends StatelessWidget {
  const _DesktopConnRow({required this.item, required this.onClose});

  final ConnectionItem item;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _NetworkBadge(network: item.network),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        item.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(
                          size: 12,
                          weight: FontWeight.w500,
                          mono: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(
                      item.process,
                      style: context.text(
                        size: 11,
                        color: cx.text2,
                        mono: true,
                      ),
                    ),
                    Text('·', style: context.text(size: 11, color: cx.text3)),
                    Text(
                      '↓ ${formatBytes(item.download)} / ↑ ${formatBytes(item.upload)}',
                      style: context.text(
                        size: 11,
                        color: cx.text3,
                        mono: true,
                      ),
                    ),
                    _ChainBadge(item: item),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SoftIconButton(
            icon: LucideIcons.x,
            size: 28,
            iconSize: 14,
            bg: cx.glassSubtle,
            tooltip: '断开连接',
            danger: true,
            onTap: onClose,
          ),
        ],
      ),
    );
  }
}

class _MobileConnRow extends StatelessWidget {
  const _MobileConnRow({required this.item, required this.onClose});

  final ConnectionItem item;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: 12,
                    weight: FontWeight.w500,
                    mono: true,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        item.process,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(size: 11, color: cx.text3),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text('·', style: context.text(size: 11, color: cx.text3)),
                    const SizedBox(width: 5),
                    Text(
                      '↓${formatBytes(item.download)}',
                      style: context.text(
                        size: 11,
                        color: cx.text3,
                        mono: true,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text('·', style: context.text(size: 11, color: cx.text3)),
                    const SizedBox(width: 5),
                    _ChainBadge(item: item, compact: true),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SoftIconButton(
            icon: LucideIcons.x,
            size: 28,
            iconSize: 14,
            radius: 999,
            bg: cx.glassSubtle,
            tooltip: '断开',
            danger: true,
            onTap: onClose,
          ),
        ],
      ),
    );
  }
}
