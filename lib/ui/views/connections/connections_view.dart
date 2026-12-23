import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../app_scope.dart';
import '../../widgets/common.dart';
import '../../widgets/feed_toolbar.dart';

class ConnectionsView extends StatelessWidget {
  static const _mobilePadding = EdgeInsets.fromLTRB(16, 4, 16, 8);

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
              ? _mobilePadding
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
                hint: isMobile ? '筛选域名或节点' : '搜索域名或节点',
                onSearch: c.searchInput(feed.setSearch, mobile: isMobile),
                onClear: c.webReadOnly ? null : c.clearConnections,
                onCloseMobileSearch: onCloseMobileSearch,
              ),
              Expanded(
                child: GlassCard.list(
                  child: list.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              c.hasRuntimeSnapshot ? '暂无活跃连接' : '内核未运行',
                              style: context.text(size: 12, color: cx.text3),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: EdgeInsets.only(
                            bottom: isMobile
                                ? mobileKeyboardInset(
                                    context,
                                    pageMargin: _mobilePadding.bottom,
                                  )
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
                            return _ConnectionRow(
                              key: ValueKey(item.id),
                              item: item,
                              mobile: isMobile,
                              onClose: c.webReadOnly
                                  ? null
                                  : () => c.closeConnection(item),
                            );
                          },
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
  const _ChainBadge({required this.item});
  final ConnectionItem item;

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

class _ConnectionTraffic extends StatelessWidget {
  const _ConnectionTraffic({required this.item});

  final ConnectionItem item;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        Text(
          '↓ ${formatBytes(item.download)} / ↑ ${formatBytes(item.upload)}',
          style: context.text(size: 11, color: context.cx.text3, mono: true),
        ),
        _ChainBadge(item: item),
      ],
    );
  }
}

class _ConnectionRow extends StatelessWidget {
  const _ConnectionRow({
    super.key,
    required this.item,
    required this.mobile,
    required this.onClose,
  });

  final ConnectionItem item;
  final bool mobile;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final host = Text(
      item.host,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.text(size: 12, weight: FontWeight.w500, mono: true),
    );
    return Padding(
      padding: mobile
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
          : const EdgeInsets.all(14),
      child: Row(
        spacing: mobile ? 8 : 10,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                Row(
                  spacing: mobile ? 8 : 6,
                  children: [
                    _NetworkBadge(network: item.network),
                    Expanded(child: host),
                  ],
                ),
                _ConnectionTraffic(item: item),
              ],
            ),
          ),
          SoftIconButton(
            icon: LucideIcons.x,
            radius: mobile ? 999 : 8,
            tooltip: mobile ? '断开' : '断开连接',
            danger: true,
            onTap: onClose,
          ),
        ],
      ),
    );
  }
}
