import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import 'control_view.dart' show AppScope;

class ConnectionsView extends StatelessWidget {
  const ConnectionsView({
    super.key,
    required this.isMobile,
    this.showMobileSearch = false,
    this.onCloseMobileSearch,
  });

  final bool isMobile;
  final bool showMobileSearch;
  final VoidCallback? onCloseMobileSearch;

  List<ConnectionItem> _filtered(List<ConnectionItem> all, String filter, String search) {
    var list = List<ConnectionItem>.from(all);
    if (filter == 'proxy') {
      list = list.where((c) => c.isProxy).toList();
    } else if (filter == 'direct') {
      list = list.where((c) => !c.isProxy).toList();
    }
    final q = search.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list
          .where((c) =>
              c.host.toLowerCase().contains(q) ||
              c.process.toLowerCase().contains(q) ||
              c.chain.toLowerCase().contains(q))
          .toList();
    }
    // Newest connections first for quick scanning of live traffic.
    list.sort((a, b) {
      final sa = a.start?.millisecondsSinceEpoch ?? 0;
      final sb = b.start?.millisecondsSinceEpoch ?? 0;
      return sb.compareTo(sa);
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return isMobile ? _buildMobile(context) : _buildDesktop(context);
  }

  Widget _buildDesktop(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final list = _filtered(c.connections, c.connFilter, c.connSearch);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              PillTabs<String>(
                value: c.connFilter,
                onChanged: c.setConnFilter,
                items: [
                  SegItem(value: 'all', label: '全部 (${c.connections.length})'),
                  const SegItem(value: 'proxy', label: '代理'),
                  const SegItem(value: 'direct', label: '直连'),
                ],
              ),
              const Spacer(),
              SizedBox(
                width: 196,
                height: 34,
                child: CxSearchField(
                  value: c.connSearch,
                  hint: '搜索域名、进程或节点...',
                  onChanged: c.setConnSearch,
                ),
              ),
              const SizedBox(width: 8),
              SoftButton(
                label: '清空',
                icon: LucideIcons.trash2,
                onTap: c.clearConnections,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: GlassCard(
              padding: EdgeInsets.zero,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(15),
                child: list.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(
                          child: Text(
                            c.running ? '暂无活跃连接' : '内核未运行',
                            style: context.text(size: 12, color: cx.text3),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: EdgeInsets.zero,
                        itemCount: list.length,
                        itemBuilder: (context, index) => _DesktopConnRow(
                          item: list[index],
                          first: index == 0,
                          onClose: () => c.closeConnection(list[index]),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobile(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final list = _filtered(c.connections, c.connFilter, c.connSearch);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showMobileSearch) ...[
            Row(
              children: [
                Expanded(
                  child: CxSearchField(
                    value: c.connSearch,
                    hint: '筛选域名或应用...',
                    autofocus: true,
                    onChanged: c.setConnSearch,
                    suffix: c.connSearch.isEmpty
                        ? null
                        : Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: SoftIconButton(
                              icon: LucideIcons.x,
                              size: 24,
                              iconSize: 13,
                              bg: Colors.transparent,
                              onTap: () => c.setConnSearch(''),
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 8),
                HoverRegion(
                  onTap: () {
                    c.setConnSearch('');
                    onCloseMobileSearch?.call();
                  },
                  builder: (context, hover) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    child: Text(
                      '取消',
                      style: context.text(size: 12, color: hover ? cx.text1 : cx.text2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              children: [
                CxChip(
                  label: '全部 ${c.connections.length}',
                  selected: c.connFilter == 'all',
                  accentStyle: true,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  onTap: () => c.setConnFilter('all'),
                ),
                const SizedBox(width: 8),
                CxChip(
                  label: '代理',
                  selected: c.connFilter == 'proxy',
                  accentStyle: true,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  onTap: () => c.setConnFilter('proxy'),
                ),
                const SizedBox(width: 8),
                CxChip(
                  label: '直连',
                  selected: c.connFilter == 'direct',
                  accentStyle: true,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  onTap: () => c.setConnFilter('direct'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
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
                        padding: EdgeInsets.zero,
                        itemCount: list.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 1,
                          thickness: 1,
                          color: cx.borderSoft,
                        ),
                        itemBuilder: (context, index) => _MobileConnRow(
                          item: list[index],
                          onClose: () => c.closeConnection(list[index]),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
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
        style: context.text(size: 10, weight: FontWeight.w600, mono: true, color: cx.text2),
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
    if (compact) {
      return Flexible(
        child: Text(
          item.chain,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text(
            size: 11,
            weight: FontWeight.w500,
            color: item.isProxy ? cx.accent : cx.text2,
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: item.isProxy ? cx.accentSoft : cx.glassSubtle,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        item.chain,
        style: context.text(
          size: 10,
          weight: FontWeight.w500,
          color: item.isProxy ? cx.accent : cx.text2,
        ),
      ),
    );
  }
}

class _DesktopConnRow extends StatelessWidget {
  const _DesktopConnRow({
    required this.item,
    required this.first,
    required this.onClose,
  });

  final ConnectionItem item;
  final bool first;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: first ? null : Border(top: BorderSide(color: cx.borderSoft)),
      ),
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
                        style: context.text(size: 12, weight: FontWeight.w500, mono: true),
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
                    Text(item.process, style: context.text(size: 11, color: cx.text2, mono: true)),
                    Text('·', style: context.text(size: 11, color: cx.text3)),
                    Text(
                      '↓ ${formatBytes(item.download)} / ↑ ${formatBytes(item.upload)}',
                      style: context.text(size: 11, color: cx.text3, mono: true),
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
                  style: context.text(size: 12, weight: FontWeight.w500, mono: true),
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
                      style: context.text(size: 11, color: cx.text3, mono: true),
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
