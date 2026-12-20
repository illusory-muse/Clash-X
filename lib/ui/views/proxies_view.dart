import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../widgets/action_fab.dart';
import '../widgets/common.dart';
import '../widgets/proxy_node_card.dart';
import 'control_view.dart' show AppScope;
import 'profiles_view.dart' show showAddProfileModal;

class ProxiesView extends StatelessWidget {
  const ProxiesView({
    super.key,
    required this.isMobile,
    this.showMobileSearch = false,
    this.onCloseMobileSearch,
  });

  final bool isMobile;
  final bool showMobileSearch;
  final VoidCallback? onCloseMobileSearch;

  int _delayRank(ProxyEntry node) {
    final delay = node.delay;
    return delay == null || delay <= 0 ? 1 << 30 : delay;
  }

  List<ProxyEntry> _filteredNodes(AppController c, ProxyGroup? group) {
    if (group == null) return [];
    var nodes = group.nodes;
    final q = c.proxySearch.trim().toLowerCase();
    if (q.isNotEmpty) {
      nodes = nodes
          .where(
            (n) =>
                n.name.toLowerCase().contains(q) ||
                n.type.toLowerCase().contains(q) ||
                protocolLabel(n.type).toLowerCase().contains(q),
          )
          .toList();
    }
    if (c.proxySortLatency) {
      if (q.isEmpty) nodes = List.of(nodes);
      nodes.sort((a, b) => _delayRank(a).compareTo(_delayRank(b)));
    }
    return nodes;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final margin = isMobile ? 16.0 : 20.0;
    if (c.profiles.isEmpty) {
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
    final group = c.currentGroup;
    final nodes = _filteredNodes(c, group);
    return Stack(
      fit: StackFit.expand,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                margin,
                isMobile ? 4 : 20,
                margin,
                isMobile ? 10 : 12,
              ),
              child: _toolbar(context, c),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth - 2 * margin;
                  final columns = isMobile || width < 430
                      ? 1
                      : width < 660
                      ? 2
                      : 3;
                  return ListView.separated(
                    key: ValueKey(group?.name),
                    padding: EdgeInsets.fromLTRB(
                      margin,
                      2,
                      margin,
                      isMobile ? 96 : 80,
                    ),
                    itemCount: nodes.isEmpty
                        ? 1
                        : (nodes.length + columns - 1) ~/ columns,
                    separatorBuilder: (_, _) =>
                        SizedBox(height: isMobile ? 8 : 12),
                    itemBuilder: (context, row) {
                      if (group == null || group.nodes.isEmpty) {
                        return _ProxyNoNodesCard(
                          controller: c,
                          mobile: isMobile,
                        );
                      }
                      if (nodes.isEmpty) {
                        return _SearchEmptyProxyCard(controller: c);
                      }
                      if (columns == 1) return _nodeCard(c, group, nodes[row]);
                      final start = row * columns;
                      return Row(
                        children: [
                          for (var col = 0; col < columns; col++) ...[
                            if (col > 0) const SizedBox(width: 12),
                            Expanded(
                              child: start + col < nodes.length
                                  ? _nodeCard(c, group, nodes[start + col])
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
        Positioned(
          right: margin,
          bottom: isMobile ? mobileFabBottom : 20,
          child: ActionFab(
            icon: LucideIcons.zap,
            tooltip: c.testingLatency ? '测速中...' : '一键测速',
            size: isMobile ? 48 : 44,
            busy: c.testingLatency,
            onTap: c.testLatency,
          ),
        ),
      ],
    );
  }

  Widget _nodeCard(AppController c, ProxyGroup group, ProxyEntry node) =>
      ProxyNodeCard(
        key: ValueKey(node.name),
        node: node,
        mobile: isMobile,
        selected: group.now == node.name,
        testing: c.isLatencyPending(node.name),
        canSelect: group.canSelect,
        onTap: () => c.selectNode(node.name),
      );

  Widget _toolbar(BuildContext context, AppController c) {
    final cx = context.cx;
    final groups = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.only(bottom: isMobile ? 2 : 0),
      child: _GroupPills(
        groups: c.visibleProxyGroups,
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
          SizedBox(
            width: 160,
            height: 34,
            child: CxSearchField(
              value: c.proxySearch,
              hint: '筛选节点...',
              onChanged: c.setProxySearch,
            ),
          ),
          const SizedBox(width: 8),
          SoftIconButton(
            icon: LucideIcons.arrowUpDown,
            size: 32,
            radius: 12,
            iconSize: 14,
            bg: cx.glassCard,
            border: Border.all(color: cx.borderSoft),
            active: c.proxySortLatency,
            tooltip: '按延迟排序',
            onTap: c.toggleProxySort,
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showMobileSearch) ...[
          Row(
            children: [
              Expanded(
                child: CxSearchField(
                  value: c.proxySearch,
                  hint: '搜索节点或协议...',
                  onChanged: c.setProxySearch,
                  suffix: c.proxySearch.isEmpty
                      ? null
                      : Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: SoftIconButton(
                            icon: LucideIcons.x,
                            size: 24,
                            iconSize: 13,
                            bg: Colors.transparent,
                            onTap: () => c.setProxySearch(''),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              HoverRegion(
                onTap: onCloseMobileSearch,
                builder: (context, hover) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 8,
                  ),
                  child: Text(
                    '取消',
                    style: context.text(
                      size: 12,
                      color: hover ? cx.text1 : cx.text2,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        groups,
      ],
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
      children: [
        for (var i = 0; i < groups.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          CxChip(
            label: groups[i].name,
            selected: groups[i].name == activeGroup,
            accentStyle: true,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            trailing: Text(
              '${groups[i].nodes.length}',
              style: context.text(
                size: 10,
                weight: FontWeight.w500,
                color: groups[i].name == activeGroup
                    ? Colors.white.withValues(alpha: 0.8)
                    : cx.text3,
                mono: true,
              ),
            ),
            onTap: () => onSelect(groups[i].name),
          ),
        ],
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
              PrimaryButton(
                label: '更新订阅',
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onTap: active == null
                    ? null
                    : () => controller.updateProfile(active.id),
              ),
              const SizedBox(width: 8),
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
