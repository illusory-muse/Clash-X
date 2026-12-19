import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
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

  @override
  Widget build(BuildContext context) {
    return isMobile ? _buildMobile(context) : _buildDesktop(context);
  }

  List<ProxyEntry> _filteredNodes(AppController c) {
    final group = c.currentGroup;
    if (group == null) return [];
    var nodes = List<ProxyEntry>.from(group.nodes);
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
      nodes.sort((a, b) {
        final da = a.delay;
        final db = b.delay;
        final va = (da == null || da <= 0) ? 1 << 30 : da;
        final vb = (db == null || db <= 0) ? 1 << 30 : db;
        return va.compareTo(vb);
      });
    }
    return nodes;
  }

  Widget _buildDesktop(BuildContext context) {
    final c = AppScope.of(context);
    if (c.profiles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 384),
            child: _ProxiesNoProfilesCard(controller: c, mobile: false),
          ),
        ),
      );
    }
    final nodes = _filteredNodes(c);
    final groupNodes = c.currentGroup?.nodes ?? const <ProxyEntry>[];

    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 86),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: _GroupPills(
                          groups: c.visibleProxyGroups,
                          activeGroup: c.activeGroup,
                          onSelect: c.selectGroup,
                          accent: false,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 172,
                      height: 34,
                      child: CxSearchField(
                        value: c.proxySearch,
                        hint: '筛选节点...',
                        onChanged: c.setProxySearch,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _OutlineIconButton(
                      icon: LucideIcons.arrowUpDown,
                      active: c.proxySortLatency,
                      tooltip: '按延迟排序',
                      onTap: c.toggleProxySort,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (groupNodes.isEmpty)
                  _ProxyNoNodesCard(controller: c, mobile: false)
                else if (nodes.isEmpty)
                  _SearchEmptyProxyCard(controller: c)
                else
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth;
                      final cols = width >= 660 ? 3 : (width >= 430 ? 2 : 1);
                      const gap = 12.0;
                      final itemWidth = (width - gap * (cols - 1)) / cols;
                      final group = c.currentGroup;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final node in nodes)
                            SizedBox(
                              width: itemWidth,
                              child: _DesktopNodeCard(
                                node: node,
                                selected: group?.now == node.name,
                                testing: c.testingLatency,
                                canSelect: group?.canSelect ?? false,
                                onTap: () => c.selectNode(node.name),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                const SizedBox(height: 72),
              ],
            ),
          ),
        ),
        Positioned(
          right: 20,
          bottom: 20,
          child: _LatencyFab(
            size: 44,
            testing: c.testingLatency,
            onTap: c.testLatency,
          ),
        ),
      ],
    );
  }

  Widget _buildMobile(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    if (c.profiles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Center(
          child: _ProxiesNoProfilesCard(controller: c, mobile: true),
        ),
      );
    }
    final nodes = _filteredNodes(c);
    final group = c.currentGroup;
    final groupNodes = group?.nodes ?? const <ProxyEntry>[];

    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
            child: Column(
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
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(bottom: 2),
                  child: _GroupPills(
                    groups: c.visibleProxyGroups,
                    activeGroup: c.activeGroup,
                    onSelect: c.selectGroup,
                    accent: true,
                  ),
                ),
                const SizedBox(height: 12),
                if (groupNodes.isEmpty)
                  _ProxyNoNodesCard(controller: c, mobile: true)
                else if (nodes.isEmpty)
                  _SearchEmptyProxyCard(controller: c)
                else
                  GlassCard(
                    padding: EdgeInsets.zero,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(15),
                      child: Column(
                        children: [
                          for (var i = 0; i < nodes.length; i++)
                            _MobileNodeRow(
                              node: nodes[i],
                              selected: group?.now == nodes[i].name,
                              testing: c.testingLatency,
                              first: i == 0,
                              onTap: () => c.selectNode(nodes[i].name),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: mobileFabBottom,
          child: _LatencyFab(
            size: 48,
            testing: c.testingLatency,
            onTap: c.testLatency,
          ),
        ),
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
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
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

class _OutlineIconButton extends StatefulWidget {
  const _OutlineIconButton({
    required this.icon,
    required this.active,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  State<_OutlineIconButton> createState() => _OutlineIconButtonState();
}

class _OutlineIconButtonState extends State<_OutlineIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final child = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: widget.active ? cx.accentSoft : cx.glassCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: cx.borderSoft),
          ),
          child: Icon(
            widget.icon,
            size: 14,
            color: widget.active ? cx.accent : (_hover ? cx.text1 : cx.text2),
          ),
        ),
      ),
    );
    return widget.tooltip == null
        ? child
        : Tooltip(message: widget.tooltip!, child: child);
  }
}

class _DesktopNodeCard extends StatelessWidget {
  const _DesktopNodeCard({
    required this.node,
    required this.selected,
    required this.testing,
    required this.canSelect,
    required this.onTap,
  });

  final ProxyEntry node;
  final bool selected;
  final bool testing;
  final bool canSelect;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final delay = node.delay;
    final showTesting = testing;
    final hasDelay = delay != null && delay > 0;
    final text = showTesting
        ? '...'
        : delay == null
        ? '—'
        : delay == 0
        ? '超时'
        : '$delay ms';
    final color = showTesting
        ? cx.text2
        : delay == null
        ? cx.text3
        : latencyColor(cx, delay);

    return GlassCard(
      radius: 13,
      padding: const EdgeInsets.all(14),
      active: selected,
      hoverable: true,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      node.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text(size: 12, weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      protocolLabel(node.type),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text(size: 10, color: cx.text3),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: cx.glassSubtle,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  regionTag(node.name),
                  style: context.text(
                    size: 10,
                    color: cx.text2,
                    mono: true,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Opacity(
                opacity: canSelect ? 1 : 0.7,
                child: SignalBars(
                  delay: hasDelay ? delay : (delay == 0 ? 0 : null),
                  testing: testing,
                ),
              ),
              const Spacer(),
              Text(
                text,
                style: context.text(
                  size: 12,
                  weight: FontWeight.w600,
                  color: color,
                  mono: true,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MobileNodeRow extends StatefulWidget {
  const _MobileNodeRow({
    required this.node,
    required this.selected,
    required this.testing,
    required this.first,
    required this.onTap,
  });

  final ProxyEntry node;
  final bool selected;
  final bool testing;
  final bool first;
  final VoidCallback onTap;

  @override
  State<_MobileNodeRow> createState() => _MobileNodeRowState();
}

class _MobileNodeRowState extends State<_MobileNodeRow> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final node = widget.node;
    final selected = widget.selected;
    final delay = node.delay;
    final text = widget.testing
        ? '...'
        : delay == null
        ? '—'
        : delay == 0
        ? '超时'
        : '$delay ms';
    final color = widget.testing
        ? cx.text2
        : delay == null
        ? cx.text3
        : latencyColor(cx, delay);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? cx.accentSoft
              : (_pressed ? cx.glassSubtle : Colors.transparent),
          border: widget.first
              ? null
              : Border(top: BorderSide(color: cx.borderSoft, width: 1)),
        ),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? cx.accent : cx.glassSubtle,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                regionTag(node.name),
                style: context.text(
                  size: 10,
                  weight: FontWeight.w700,
                  mono: true,
                  color: selected ? Colors.white : cx.text2,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          node.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text(
                            size: 12,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: 6),
                        Icon(
                          LucideIcons.circleCheck,
                          size: 13,
                          color: cx.accent,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    protocolLabel(node.type),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(size: 10, color: cx.text3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              text,
              style: context.text(
                size: 12,
                weight: FontWeight.w600,
                color: color,
                mono: true,
              ),
            ),
            const SizedBox(width: 9),
            SignalBars(delay: delay, testing: widget.testing),
          ],
        ),
      ),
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
                    : () {
                        if (active.url.trim().isEmpty) {
                          controller.showToast('「${active.name}」是本地配置，无法在线更新');
                          return;
                        }
                        controller.updateProfile(active.id);
                      },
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

class _LatencyFab extends StatefulWidget {
  const _LatencyFab({
    required this.size,
    required this.testing,
    required this.onTap,
  });

  final double size;
  final bool testing;
  final VoidCallback onTap;

  @override
  State<_LatencyFab> createState() => _LatencyFabState();
}

class _LatencyFabState extends State<_LatencyFab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _hover = false;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    if (widget.testing) _pulse.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _LatencyFab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.testing && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!widget.testing && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Tooltip(
      message: widget.testing ? '测速中...' : '一键测速',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTapDown: (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTapUp: (_) => setState(() => _pressed = false),
          onTap: widget.testing ? null : widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : (_hover ? 1.05 : 1.0),
            duration: const Duration(milliseconds: 150),
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: cx.accent,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: cx.accent.withValues(alpha: 0.36),
                    blurRadius: 16,
                    spreadRadius: -4,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: FadeTransition(
                opacity: Tween<double>(begin: 0.55, end: 1).animate(_pulse),
                child: Icon(
                  LucideIcons.zap,
                  size: widget.size * 0.4,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
