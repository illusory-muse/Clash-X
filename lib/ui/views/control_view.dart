import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/speed_chart.dart';
import 'profiles_view.dart' show showAddProfileModal;

class ControlView extends StatelessWidget {
  const ControlView({
    super.key,
    required this.controller,
    required this.isMobile,
  });

  final AppController controller;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    return isMobile ? _buildMobile(context) : _buildDesktop(context);
  }

  // ---------------------------------------------------------------------------
  // Desktop / Web
  // ---------------------------------------------------------------------------

  Widget _buildDesktop(BuildContext context) {
    final c = controller;
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 86),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!c.running && c.coreError != null && !c.connecting) ...[
                  _ErrorBanner(controller: c),
                  const SizedBox(height: 14),
                ],
                const _DesktopHero(),
                const SizedBox(height: 14),
                const Row(
                  children: [
                    Expanded(child: _TunCard()),
                    SizedBox(width: 14),
                    Expanded(child: _SystemProxyCard()),
                    SizedBox(width: 14),
                    Expanded(child: _ModeCard()),
                  ],
                ),
                const SizedBox(height: 14),
                const _ProfileStrip(isMobile: false),
                const SizedBox(height: 14),
                const _BottomStrip(),
              ],
            ),
          ),
        ),
        if (!c.isWeb)
          Positioned(
            right: 20,
            bottom: 20,
            child: _PowerFab(controller: c, size: 44),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Mobile
  // ---------------------------------------------------------------------------

  Widget _buildMobile(BuildContext context) {
    final c = controller;
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!c.running && c.coreError != null && !c.connecting) ...[
                  _ErrorBanner(controller: c, compact: true),
                  const SizedBox(height: 12),
                ],
                const _MobileHeroChart(),
                const SizedBox(height: 12),
                const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        children: [
                          SizedBox(
                            height: 174,
                            child: _ModeCard(mobileBento: true),
                          ),
                          SizedBox(height: 12),
                          SizedBox(height: 84, child: _LanIpCard(mobile: true)),
                        ],
                      ),
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        children: [
                          SizedBox(height: 86, child: _ExitIpCard()),
                          SizedBox(height: 12),
                          SizedBox(height: 172, child: _MobileTrafficCard()),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const _ProfileStrip(isMobile: true),
              ],
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: mobileFabBottom,
          child: _PowerFab(controller: c, size: 48),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.controller, this.compact = false});

  final AppController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      padding: EdgeInsets.all(compact ? 12 : 14),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: cx.bad.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(LucideIcons.triangleAlert, size: 16, color: cx.bad),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '内核未运行',
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  controller.coreError ?? '',
                  maxLines: compact ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(size: 11, color: cx.text3, height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SoftButton(
            label: '重试',
            icon: LucideIcons.refreshCw,
            onTap: controller.connecting ? null : controller.reconnect,
          ),
        ],
      ),
    );
  }
}

class _RefreshAction extends StatefulWidget {
  const _RefreshAction({
    required this.spinning,
    required this.onTap,
    this.size = 14,
    this.tooltip,
  });

  final bool spinning;
  final VoidCallback? onTap;
  final double size;
  final String? tooltip;

  @override
  State<_RefreshAction> createState() => _RefreshActionState();
}

class _RefreshActionState extends State<_RefreshAction>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _ac.repeat();
  }

  @override
  void didUpdateWidget(covariant _RefreshAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spinning && !_ac.isAnimating) {
      _ac.repeat();
    } else if (!widget.spinning && _ac.isAnimating) {
      _ac.stop();
      _ac.value = 0;
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return HoverRegion(
      onTap: widget.onTap,
      builder: (context, hover) {
        final icon = RotationTransition(
          turns: _ac,
          child: Icon(
            LucideIcons.refreshCw,
            size: widget.size,
            color: hover ? cx.text1 : cx.text3,
          ),
        );
        final padded = Padding(padding: const EdgeInsets.all(4), child: icon);
        if (widget.tooltip == null) return padded;
        return Tooltip(message: widget.tooltip!, child: padded);
      },
    );
  }
}

class _DesktopHero extends StatelessWidget {
  const _DesktopHero();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final down = formatSpeed(c.running ? c.downSpeed : 0);
    final up = formatSpeed(c.running ? c.upSpeed : 0);
    final exit = c.exitIpInfo;
    final ipText = c.checkingExitIp ? '检测中...' : (exit?.ip ?? '—');
    final regionText = c.checkingExitIp
        ? '正在探测出口'
        : (exit != null
              ? exit.region
              : (c.exitIpError ?? (c.running ? '点击刷新检测出口' : '内核未运行')));

    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final showUp = constraints.maxWidth > 470;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  StatusOrb(on: c.running, size: 8),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                ipText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.text(
                                  size: 16,
                                  weight: FontWeight.w700,
                                  mono: true,
                                  letterSpacing: -0.3,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            _RefreshAction(
                              spinning: c.checkingExitIp,
                              onTap: c.running ? () => c.checkExitIp() : null,
                              size: 14,
                              tooltip: '重新检测出口',
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          regionText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text(size: 11, color: cx.text3),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      _SpeedBlock(
                        label: '↓ 下载',
                        value: down.value,
                        unit: down.unit,
                        primary: true,
                        monoSize: 20,
                      ),
                      if (showUp) ...[
                        const SizedBox(width: 18),
                        _SpeedBlock(
                          label: '↑ 上传',
                          value: up.value,
                          unit: up.unit,
                          primary: false,
                          monoSize: 16,
                        ),
                      ],
                    ],
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 56,
            child: SpeedChart(
              downHistory: c.downHistory,
              upHistory: c.upHistory,
            ),
          ),
        ],
      ),
    );
  }
}

class _SpeedBlock extends StatelessWidget {
  const _SpeedBlock({
    required this.label,
    required this.value,
    required this.unit,
    required this.primary,
    required this.monoSize,
  });

  final String label;
  final String value;
  final String unit;
  final bool primary;
  final double monoSize;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: context.text(size: 10, color: cx.text3)),
        const SizedBox(height: 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSpeedText(
              value: value,
              style: context.text(
                size: monoSize,
                weight: primary ? FontWeight.w600 : FontWeight.w500,
                color: primary ? cx.text1 : cx.text2,
                mono: true,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(width: 3),
            Text(unit, style: context.text(size: 10, color: cx.text3)),
          ],
        ),
      ],
    );
  }
}

class _TunCard extends StatelessWidget {
  const _TunCard();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final on = c.tunActive;
    return SizedBox(
      height: 104,
      child: GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: on ? cx.accent : cx.glassSubtle,
                    shape: BoxShape.circle,
                    boxShadow: on
                        ? [
                            BoxShadow(
                              color: cx.accentGlow,
                              blurRadius: 12,
                              spreadRadius: -2,
                              offset: const Offset(0, 4),
                            ),
                          ]
                        : null,
                  ),
                  child: Icon(
                    LucideIcons.shieldCheck,
                    size: 16,
                    color: on ? Colors.white : cx.text2,
                  ),
                ),
                MacSwitch(
                  value: on,
                  onChanged: c.masterBusy ? null : (v) => c.setTun(v),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '虚拟网卡 TUN',
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  on ? '接管全系统流量' : '已关闭',
                  style: context.text(size: 11, color: cx.text3),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SystemProxyCard extends StatelessWidget {
  const _SystemProxyCard();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final on = c.systemProxyActive;
    final supported = c.supportsSystemProxy;
    return SizedBox(
      height: 104,
      child: Opacity(
        opacity: supported ? 1 : 0.72,
        child: GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: on ? cx.accent : cx.glassSubtle,
                      shape: BoxShape.circle,
                      boxShadow: on
                          ? [
                              BoxShadow(
                                color: cx.accentGlow,
                                blurRadius: 12,
                                spreadRadius: -2,
                                offset: const Offset(0, 4),
                              ),
                            ]
                          : null,
                    ),
                    child: Icon(
                      LucideIcons.laptop,
                      size: 16,
                      color: on ? Colors.white : cx.text2,
                    ),
                  ),
                  MacSwitch(
                    value: on,
                    onChanged: supported && !c.masterBusy
                        ? (v) => c.setSystemProxy(v)
                        : null,
                  ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '系统代理',
                    style: context.text(size: 12, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    supported ? '127.0.0.1:${c.mixedPort}' : '仅在桌面客户端可用',
                    style: context.text(
                      size: 11,
                      color: cx.text3,
                      mono: supported,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({this.mobileBento = false});

  final bool mobileBento;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final mode = c.settings.mode;
    final desc = mode == 'rule'
        ? '按分流规则'
        : mode == 'global'
        ? '全局代理'
        : '全部直连';
    const modes = [('rule', '规则'), ('global', '全局'), ('direct', '直连')];

    if (mobileBento) {
      return GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(LucideIcons.gitBranch, size: 14, color: cx.text2),
                const SizedBox(width: 6),
                Text(
                  '出站模式',
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final m in modes)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1.5),
                  child: _ModeRow(
                    label: m.$2,
                    selected: mode == m.$1,
                    onTap: () => c.setMode(m.$1),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return SizedBox(
      height: 104,
      child: GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Text(
                  '出站模式',
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                const Spacer(),
                Text(desc, style: context.text(size: 10, color: cx.text3)),
              ],
            ),
            AppleSegmented<String>(
              items: const [
                SegItem(value: 'rule', label: '规则'),
                SegItem(value: 'global', label: '全局'),
                SegItem(value: 'direct', label: '直连'),
              ],
              value: mode,
              onChanged: c.setMode,
              height: 30,
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeRow extends StatefulWidget {
  const _ModeRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ModeRow> createState() => _ModeRowState();
}

class _ModeRowState extends State<_ModeRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? cx.accentSoft
                : (_hover
                      ? (cx.isDark
                            ? Colors.white.withValues(alpha: 0.05)
                            : const Color(0x0D007AFF))
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Text(
                widget.label,
                style: context.text(
                  size: 12,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? cx.accent : cx.text2,
                ),
              ),
              const Spacer(),
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: selected ? cx.accent : Colors.transparent,
                  shape: BoxShape.circle,
                  border: selected
                      ? null
                      : Border.all(color: cx.borderStrong, width: 1.5),
                ),
                child: selected
                    ? Center(
                        child: Container(
                          width: 5.5,
                          height: 5.5,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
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
              padding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 12),
              onTap: () => showAddProfileModal(context, c),
            ),
          ],
        ),
      );
    }
    final nodes = math.max(countProxyNodes(p.rawYaml), c.leafNodeCount);
    final updating = c.updatingProfiles.contains(p.id);
    final subtitle = isMobile
        ? '$nodes 个节点 · ${formatRelativeTime(p.updatedAt)}'
        : '$nodes 个节点 · 更新于 ${formatRelativeTime(p.updatedAt)}';

    return GlassCard(
      padding: isMobile
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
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
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(size: 12, weight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: isMobile ? 6 : 6,
                        vertical: isMobile ? 1.5 : 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: cx.accentSoft,
                        borderRadius: BorderRadius.circular(isMobile ? 999 : 6),
                      ),
                      child: Text(
                        '使用中',
                        style: context.text(
                          size: 10,
                          weight: FontWeight.w500,
                          color: cx.accent,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(subtitle, style: context.text(size: 11, color: cx.text3)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isMobile)
            SoftIconButton(
              icon: LucideIcons.refreshCw,
              size: 32,
              iconSize: 14,
              radius: 999,
              bg: cx.glassSubtle,
              tooltip: '更新订阅',
              onTap: updating ? null : () => c.updateProfile(p.id),
            )
          else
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

class _BottomStrip extends StatelessWidget {
  const _BottomStrip();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return SizedBox(
      height: 76,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Expanded(flex: 4, child: _SessionTrafficCard()),
          const SizedBox(width: 14),
          Expanded(
            flex: 4,
            child: GlassCard(
              padding: const EdgeInsets.all(14),
              hoverable: true,
              onTap: () => c.setTab('connections'),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '活跃连接',
                          style: context.text(
                            size: 11,
                            color: context.cx.text3,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${c.connections.length}',
                          style: context.text(
                            size: 14,
                            weight: FontWeight.w600,
                            mono: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _StripIcon(icon: LucideIcons.arrowLeftRight),
                ],
              ),
            ),
          ),
          const SizedBox(width: 14),
          const Expanded(flex: 4, child: _LanIpCard()),
        ],
      ),
    );
  }
}

class _StripIcon extends StatelessWidget {
  const _StripIcon({required this.icon});
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: cx.glassSubtle,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 16, color: cx.text2),
    );
  }
}

String _compactBytes(int bytes) {
  if (bytes <= 0) return '0B';
  const kb = 1024.0;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)}G';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(0)}M';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)}K';
  return '${bytes}B';
}

class _SessionTrafficCard extends StatelessWidget {
  const _SessionTrafficCard();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final total = c.running ? c.downTotal + c.upTotal : 0;
    final totalUnit = formatBytesUnit(total, decimals: 2);
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('本次流量', style: context.text(size: 11, color: cx.text3)),
                const SizedBox(height: 3),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(
                      child: Text(
                        totalUnit.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(
                          size: 14,
                          weight: FontWeight.w600,
                          mono: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      totalUnit.unit,
                      style: context.text(
                        size: 10,
                        color: cx.text3,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '↓ ${_compactBytes(c.running ? c.downTotal : 0)}',
                style: context.text(size: 10, color: cx.text3, mono: true),
              ),
              const SizedBox(height: 2),
              Text(
                '↑ ${_compactBytes(c.running ? c.upTotal : 0)}',
                style: context.text(size: 10, color: cx.text3, mono: true),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LanIpCard extends StatelessWidget {
  const _LanIpCard({this.mobile = false});

  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    if (mobile) {
      return GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Icon(LucideIcons.smartphone, size: 14, color: cx.text3),
                const SizedBox(width: 6),
                Text(
                  '内网 IP',
                  style: context.text(
                    size: 11,
                    weight: FontWeight.w500,
                    color: cx.text3,
                  ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.lanIp,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: 12,
                    weight: FontWeight.w600,
                    mono: true,
                  ),
                ),
                const SizedBox(height: 2),
                Text('局域网', style: context.text(size: 10, color: cx.text3)),
              ],
            ),
          ],
        ),
      );
    }
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('内网 IP', style: context.text(size: 11, color: cx.text3)),
                const SizedBox(height: 3),
                Text(
                  c.lanIp,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: 14,
                    weight: FontWeight.w600,
                    mono: true,
                  ),
                ),
              ],
            ),
          ),
          _StripIcon(icon: LucideIcons.network),
        ],
      ),
    );
  }
}

class _MobileHeroChart extends StatelessWidget {
  const _MobileHeroChart();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final down = formatSpeed(c.running ? c.downSpeed : 0);
    final up = formatSpeed(c.running ? c.upSpeed : 0);
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(LucideIcons.gauge, size: 16, color: cx.text2),
              const SizedBox(width: 8),
              Text(
                '网络速度',
                style: context.text(size: 12, weight: FontWeight.w600),
              ),
              const Spacer(),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '↑ ',
                    style: context.text(size: 11, color: cx.text2, mono: true),
                  ),
                  Text(
                    up.value,
                    style: context.text(
                      size: 11,
                      color: cx.text1,
                      weight: FontWeight.w600,
                      mono: true,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Text(up.unit, style: context.text(size: 10, color: cx.text3)),
                  const SizedBox(width: 10),
                  Text(
                    '↓ ',
                    style: context.text(size: 11, color: cx.text2, mono: true),
                  ),
                  Text(
                    down.value,
                    style: context.text(
                      size: 11,
                      color: cx.text1,
                      weight: FontWeight.w600,
                      mono: true,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Text(
                    down.unit,
                    style: context.text(size: 10, color: cx.text3),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 108,
            child: SpeedChart(
              downHistory: c.downHistory,
              upHistory: c.upHistory,
            ),
          ),
        ],
      ),
    );
  }
}

class _ExitIpCard extends StatelessWidget {
  const _ExitIpCard();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final exit = c.exitIpInfo;
    final ip = c.checkingExitIp ? '检测中...' : (exit?.ip ?? '未检测');
    final region = c.checkingExitIp
        ? '正在探测出口'
        : (exit != null
              ? exit.region
              : (c.exitIpError ?? (c.running ? '点击重新检测出口' : '内核未运行')));
    return GlassCard(
      padding: const EdgeInsets.all(14),
      hoverable: true,
      onTap: c.running ? () => c.checkExitIp() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(LucideIcons.radar, size: 14, color: cx.text3),
              const SizedBox(width: 6),
              Text(
                '出口检测',
                style: context.text(
                  size: 11,
                  weight: FontWeight.w500,
                  color: cx.text3,
                ),
              ),
              const Spacer(),
              RotationTransition(
                turns: AlwaysStoppedAnimation(c.checkingExitIp ? 0.25 : 0),
                child: Icon(LucideIcons.refreshCw, size: 12, color: cx.text3),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                ip,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text(
                  size: 12,
                  weight: FontWeight.w600,
                  mono: true,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                region,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text(size: 10, color: cx.text3),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MobileTrafficCard extends StatelessWidget {
  const _MobileTrafficCard();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final down = c.running ? c.downTotal : 0;
    final up = c.running ? c.upTotal : 0;
    final total = down + up;
    final totalUnit = formatBytesUnit(total, decimals: 2);
    final downUnit = formatBytesUnit(down, decimals: 1);
    final upUnit = formatBytesUnit(up, decimals: 1);
    final downFlex = total > 0 ? math.max(1, (down * 1000 / total).round()) : 1;
    final upFlex = total > 0 ? math.max(1, (up * 1000 / total).round()) : 1;

    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(LucideIcons.activity, size: 14, color: cx.text2),
              const SizedBox(width: 6),
              Text(
                '本次流量',
                style: context.text(size: 12, weight: FontWeight.w600),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    totalUnit.value,
                    style: context.text(
                      size: 18,
                      weight: FontWeight.w700,
                      mono: true,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    totalUnit.unit,
                    style: context.text(
                      size: 11,
                      weight: FontWeight.w500,
                      color: cx.text3,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                height: 10,
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  color: cx.glassSubtle,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: total <= 0
                    ? const SizedBox.shrink()
                    : Row(
                        children: [
                          Expanded(
                            flex: downFlex,
                            child: Container(
                              decoration: BoxDecoration(
                                color: cx.accent,
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          Expanded(
                            flex: upFlex,
                            child: Container(
                              decoration: BoxDecoration(
                                color: cx.accent2.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
          Column(
            children: [
              _TrafficLegendRow(
                dotColor: cx.accent,
                label: '下载',
                value: downUnit.value,
                unit: downUnit.unit,
                weight: FontWeight.w600,
              ),
              const SizedBox(height: 4),
              _TrafficLegendRow(
                dotColor: cx.accent2.withValues(alpha: 0.85),
                label: '上传',
                value: upUnit.value,
                unit: upUnit.unit,
                weight: FontWeight.w500,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TrafficLegendRow extends StatelessWidget {
  const _TrafficLegendRow({
    required this.dotColor,
    required this.label,
    required this.value,
    required this.unit,
    required this.weight,
  });

  final Color dotColor;
  final String label;
  final String value;
  final String unit;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: context.text(size: 11, color: cx.text3)),
        const Spacer(),
        Text(value, style: context.text(size: 11, weight: weight, mono: true)),
        const SizedBox(width: 3),
        Text(unit, style: context.text(size: 10, color: cx.text3)),
      ],
    );
  }
}

class _PowerFab extends StatefulWidget {
  const _PowerFab({required this.controller, required this.size});

  final AppController controller;
  final double size;

  @override
  State<_PowerFab> createState() => _PowerFabState();
}

class _PowerFabState extends State<_PowerFab> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = widget.controller;
    final on = c.proxyMasterOn;
    final busy = c.masterBusy;
    // Design update: when OFF highlight the FAB in accent blue to invite
    // turning on; when ON keep it understated.
    final highlight = !on;
    final bg = highlight ? cx.accent : cx.glassSubtle;
    final fg = highlight ? Colors.white : cx.text3;
    final icon = busy
        ? SizedBox(
            width: widget.size * 0.4,
            height: widget.size * 0.4,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(fg),
            ),
          )
        : Icon(
            on ? LucideIcons.power : LucideIcons.play,
            size: widget.size * 0.4,
            color: fg,
          );
    final tooltip = busy
        ? '处理中...'
        : on
        ? (c.isAndroid ? '断开 VPN' : '关闭代理')
        : (c.isAndroid ? '连接 VPN' : '开启代理');
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTapDown: (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTapUp: (_) => setState(() => _pressed = false),
          onTap: busy ? null : c.togglePower,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : (_hover ? 1.05 : 1.0),
            duration: const Duration(milliseconds: 150),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: bg,
                shape: BoxShape.circle,
                border: highlight ? null : Border.all(color: cx.borderSoft),
                boxShadow: highlight
                    ? [
                        BoxShadow(
                          color: cx.accent.withValues(alpha: 0.35),
                          blurRadius: 16,
                          spreadRadius: -4,
                          offset: const Offset(0, 6),
                        ),
                      ]
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.06),
                          blurRadius: 3,
                          offset: const Offset(0, 1),
                        ),
                      ],
              ),
              child: Center(child: icon),
            ),
          ),
        ),
      ),
    );
  }
}

/// Simple InheritedNotifier so views can access the controller and rebuild on changes.
class AppScope extends InheritedNotifier<AppController> {
  const AppScope({
    super.key,
    required AppController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found');
    return scope!.notifier!;
  }
}
