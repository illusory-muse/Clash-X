import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/adaptive_columns.dart';
import '../../../utils/format.dart';
import '../../app_scope.dart';
import '../../widgets/action_fab.dart';
import '../../widgets/adaptive_grid_scroll.dart';
import '../../widgets/common.dart';
import '../profiles/add_profile_modal.dart' show showAddProfileModal;
import 'proxy_node_card.dart';

class ProxiesView extends StatelessWidget {
  const ProxiesView({
    super.key,
    required this.isMobile,
    this.onCloseMobileSearch,
    this.compactSearch = false,
  });

  final bool isMobile;
  final bool compactSearch;
  final VoidCallback? onCloseMobileSearch;

  int _delayRank(ProxyEntry node) {
    final delay = node.delay;
    if (delay == null) return 999998;
    if (delay <= 0) return 999999;
    return delay;
  }

  // Keep positions instead of copying entries. Lazy rows can then pick up a
  // completed delay even if they were offscreen when its worker finished.
  List<int>? _filteredIndices(AppController c, ProxyGroup? group) {
    final q = c.proxySearch.trim().toLowerCase();
    if (group == null || (q.isEmpty && !c.proxySortLatency)) return null;
    final nodes = group.nodes;
    final indices = [
      for (final (index, n) in nodes.indexed)
        if (q.isEmpty ||
            n.name.toLowerCase().contains(q) ||
            n.type.toLowerCase().contains(q) ||
            protocolLabel(n.type).toLowerCase().contains(q))
          index,
    ];
    if (c.proxySortLatency) {
      indices.sort((a, b) {
        final byDelay = _delayRank(nodes[a]).compareTo(_delayRank(nodes[b]));
        return byDelay != 0 ? byDelay : a.compareTo(b);
      });
    }
    return indices;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return ListenableBuilder(
      listenable: c.proxyList,
      builder: (context, _) => _page(context, c),
    );
  }

  Widget _page(BuildContext context, AppController c) {
    final margin = isMobile ? 16.0 : 20.0;
    final groups = c.visibleProxyGroups;
    if (c.profiles.isEmpty && (!c.isWeb || groups.isEmpty)) {
      return Padding(
        padding: isMobile
            ? const EdgeInsets.fromLTRB(16, 0, 16, 16)
            : const EdgeInsets.all(20),
        child: Center(
          child: SizedBox(
            width: isMobile ? double.infinity : 384,
            child: _ProxiesNoProfilesCard(controller: c, mobile: isMobile),
          ),
        ),
      );
    }
    final index = groups.indexWhere((g) => g.name == c.activeGroup);
    final order = index == -1 ? 0 : index;
    final group = groups.isEmpty ? null : groups[order];
    final unavailable = group == null || group.nodes.isEmpty
        ? null
        : c.proxyList.selectionUnavailable(group);
    return Stack(
      fit: StackFit.expand,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: compactSearch
                  ? EdgeInsets.symmetric(horizontal: margin, vertical: 2)
                  : EdgeInsets.fromLTRB(
                      margin,
                      isMobile ? 4 : 20,
                      margin,
                      isMobile ? 10 : 12,
                    ),
              child: _toolbar(context, c, groups),
            ),
            if (unavailable != null)
              Padding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, 8),
                child: Text(
                  unavailable,
                  style: context.text(size: 12, color: context.cx.text2),
                ),
              ),
            Expanded(
              child: group == null
                  ? _nodeList(c, group, margin, unavailable == null)
                  : CxPageSwitcher(
                      pageKey: group.name,
                      order: order,
                      child: _nodeList(c, group, margin, unavailable == null),
                    ),
            ),
          ],
        ),
        if (!compactSearch)
          Positioned(
            right: margin,
            bottom: isMobile ? mobileFabBottom : 20,
            child: ActionFab(
              icon: LucideIcons.zap,
              tooltip: c.testingLatency ? '测速中...' : '一键测速',
              size: isMobile ? 48 : 44,
              busy: c.testingLatency,
              onTap: c.proxyList.ready && group != null ? c.testLatency : null,
            ),
          ),
      ],
    );
  }

  Widget _nodeList(
    AppController c,
    ProxyGroup? group,
    double margin,
    bool selectable,
  ) {
    final indices = _filteredIndices(c, group);
    final count = indices?.length ?? group?.nodes.length ?? 0;
    final pending = group == null ? null : c.proxyList.pendingNode(group.name);
    Widget card(int i) => _nodeCard(
      c,
      group!,
      group.nodes[indices?[i] ?? i],
      selectable,
      pending,
    );
    final filter = (c.proxySearch, c.proxySortLatency);
    return LayoutBuilder(
      key: PageStorageKey((c.activeProfileId, group?.name)),
      builder: (context, constraints) {
        final gap = isMobile ? 8.0 : 12.0;
        final width = constraints.maxWidth - 2 * margin;
        final columns = isMobile
            ? 1
            : adaptiveColumnCount(width: width, minItemWidth: 220, gap: gap);
        final rows = (count + columns - 1) ~/ columns;
        final bottom = compactSearch
            ? 2.0
            : isMobile
            ? 96.0
            : 80.0;
        final padding = EdgeInsets.fromLTRB(
          margin,
          2,
          margin,
          bottom + (isMobile ? mobileKeyboardInset(context) : 0),
        );
        // Uniform padded rows give the lazy list an exact scroll extent.
        final trailingGap = compactSearch || rows == 0 ? 0.0 : gap;
        return AdaptiveGridScroll(
          key: ValueKey(filter),
          columns: columns,
          rows: rows,
          gap: gap,
          insets: padding,
          builder: (controller) => ListView.builder(
            controller: controller,
            primary: false,
            padding: padding.copyWith(bottom: padding.bottom - trailingGap),
            itemCount: rows == 0 ? 1 : rows,
            itemBuilder: (context, row) {
              if (group == null || group.nodes.isEmpty) {
                return _ProxyNoNodesCard(controller: c, mobile: isMobile);
              }
              if (count == 0) {
                return _SearchEmptyProxyCard(controller: c);
              }
              final start = row * columns;
              return Padding(
                padding: EdgeInsets.only(
                  bottom: row == rows - 1 ? trailingGap : gap,
                ),
                child: columns == 1
                    ? card(row)
                    : Row(
                        spacing: gap,
                        children: [
                          for (var col = 0; col < columns; col++)
                            Expanded(
                              child: start + col < count
                                  ? card(start + col)
                                  : const SizedBox.shrink(),
                            ),
                        ],
                      ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _nodeCard(
    AppController c,
    ProxyGroup group,
    ProxyEntry node,
    bool selectable,
    String? pending,
  ) {
    final switching = pending == node.name;
    Widget card(ProxyEntry value, {bool testing = false}) => ProxyNodeCard(
      key: ValueKey(node.name),
      node: value,
      mobile: isMobile,
      selected: group.now == node.name,
      switching: switching,
      testing: testing,
      unifiedDelay: c.unifiedDelay,
      onTap: !selectable || switching
          ? null
          : () {
              if (c.activeGroup == group.name) c.selectNode(node.name);
            },
    );
    final latency = c.proxyList.latencyResult(node.name);
    if (latency == null) return card(node);
    return ValueListenableBuilder<ProxyEntry?>(
      valueListenable: latency,
      builder: (context, result, _) =>
          card(result ?? node, testing: result == null),
    );
  }

  Widget _toolbar(
    BuildContext context,
    AppController c,
    List<ProxyGroup> visible,
  ) {
    final cx = context.cx;
    final groups = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.only(bottom: isMobile ? 2 : 0),
      child: _GroupPills(
        groups: visible,
        activeGroup: c.activeGroup,
        onSelect: c.selectGroup,
        accent: isMobile,
      ),
    );
    if (!isMobile) {
      return Row(
        children: [
          Expanded(child: groups),
          const SizedBox(width: 8),
          DesktopSearchActions(
            value: c.proxySearch,
            hint: '筛选节点',
            fieldWidth: 160,
            clearable: false,
            onChanged: c.searchInput(c.setProxySearch, mobile: false),
            action: SoftIconButton(
              icon: LucideIcons.arrowUpDown,
              size: 36,
              radius: 12,
              iconSize: 14,
              bg: cx.glassCard,
              border: Border.all(color: cx.borderSoft),
              active: c.proxySortLatency,
              tooltip: '按延迟排序',
              onTap: c.toggleProxySort,
            ),
          ),
        ],
      );
    }
    return MobileSearchToolbar(
      tabs: groups,
      value: c.proxySearch,
      hint: '搜索节点或协议',
      onChanged: c.searchInput(c.setProxySearch, mobile: true),
      onCancel: onCloseMobileSearch,
    );
  }
}

class _GroupPills extends StatelessWidget {
  const _GroupPills({
    required this.groups,
    required this.activeGroup,
    required this.onSelect,
    required this.accent,
  });

  final List<ProxyGroup> groups;
  final String activeGroup;
  final ValueChanged<String> onSelect;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    if (groups.isEmpty) {
      return Text('暂无分组', style: context.text(size: 12, color: cx.text3));
    }
    if (!accent) {
      return PillTabs<String>(
        value: activeGroup,
        onChanged: onSelect,
        items: [for (final g in groups) SegItem(value: g.name, label: g.name)],
      );
    }
    return Row(
      spacing: 8,
      children: [
        for (final group in groups)
          CxChip(
            label: group.name,
            selected: group.name == activeGroup,
            onTap: () => onSelect(group.name),
          ),
      ],
    );
  }
}

class _ProxiesNoProfilesCard extends StatelessWidget {
  const _ProxiesNoProfilesCard({
    required this.controller,
    required this.mobile,
  });

  final AppController controller;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      padding: EdgeInsets.symmetric(
        horizontal: mobile ? 24 : 32,
        vertical: mobile ? 48 : 40,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: cx.glassSubtle,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(LucideIcons.globe, size: 24, color: cx.text3),
          ),
          const SizedBox(height: 12),
          Text('暂无节点', style: context.text(size: 14, weight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
            '请先添加订阅链接或本地配置文件',
            textAlign: TextAlign.center,
            style: context.text(size: 12, color: cx.text3, height: 1.4),
          ),
          const SizedBox(height: 12),
          PrimaryButton(
            label: '添加配置',
            icon: LucideIcons.plus,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onTap: () => showAddProfileModal(context, controller),
          ),
        ],
      ),
    );
  }
}

class _ProxyNoNodesCard extends StatelessWidget {
  const _ProxyNoNodesCard({required this.controller, required this.mobile});

  final AppController controller;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final active = controller.activeProfileOrNull;
    return GlassCard(
      padding: EdgeInsets.symmetric(horizontal: mobile ? 20 : 24, vertical: 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: cx.glassSubtle,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(LucideIcons.serverOff, size: 20, color: cx.text3),
          ),
          const SizedBox(height: 10),
          Text(
            '当前配置无可用节点',
            style: context.text(size: 12, weight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            '可能订阅为空或节点尚未拉取',
            textAlign: TextAlign.center,
            style: context.text(size: 11, color: cx.text3),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (active != null && active.isSubscription) ...[
                PrimaryButton(
                  label: '更新订阅',
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: () => controller.updateProfile(active.id),
                  enabled: controller.canUpdateProfile(active),
                ),
                const SizedBox(width: 8),
              ],
              SoftButton(
                label: '前往配置',
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                bg: cx.glassSubtle,
                border: false,
                onTap: () => controller.setTab('profiles'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SearchEmptyProxyCard extends StatelessWidget {
  const _SearchEmptyProxyCard({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: cx.glassSubtle,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(LucideIcons.searchX, size: 20, color: cx.text3),
          ),
          const SizedBox(height: 10),
          Text(
            '未找到匹配「${controller.proxySearch}」的节点',
            textAlign: TextAlign.center,
            style: context.text(size: 12, weight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          SoftButton(
            label: '清空搜索',
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            bg: cx.accentSoft,
            fg: cx.accent,
            border: false,
            onTap: () => controller.setProxySearch(''),
          ),
        ],
      ),
    );
  }
}
