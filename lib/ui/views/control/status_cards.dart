part of '../control_view.dart';

class _BottomStrip extends StatelessWidget {
  const _BottomStrip();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return _CardRow(
      minHeight: 69.5,
      children: [
        const _SessionTrafficCard(),
        GlassCard(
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
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    ValueListenableBuilder<int>(
                      valueListenable: c.connections.count,
                      builder: (context, count, _) => Text(
                        '$count',
                        style: context.text(
                          size: 14,
                          weight: FontWeight.w600,
                          mono: true,
                          height: 20 / 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _StripIcon(icon: LucideIcons.arrowLeftRight),
            ],
          ),
        ),
        const _LanIpCard(),
      ],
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
        borderRadius: BorderRadius.circular(12),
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
                Text(
                  '本次流量',
                  style: context.text(size: 11, color: cx.text3, height: 1.5),
                ),
                const SizedBox(height: 2),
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
                          height: 20 / 14,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      totalUnit.unit,
                      style: context.text(
                        size: 11,
                        color: cx.text3,
                        weight: FontWeight.w400,
                        height: 1.5,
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
                style: context.text(
                  size: 11,
                  color: cx.text3,
                  mono: true,
                  height: 1.625,
                ),
              ),
              Text(
                '↑ ${_compactBytes(c.running ? c.upTotal : 0)}',
                style: context.text(
                  size: 11,
                  color: cx.text3,
                  mono: true,
                  height: 1.625,
                ),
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
                Text(
                  '内网 IP',
                  style: context.text(size: 11, color: cx.text3, height: 1.5),
                ),
                const SizedBox(height: 2),
                Text(
                  c.lanIp,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: 14,
                    weight: FontWeight.w600,
                    mono: true,
                    height: 20 / 14,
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
                style: context.text(size: 11, color: cx.text3),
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
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        totalUnit.value,
                        style: context.text(
                          size: 18,
                          weight: FontWeight.w700,
                          mono: true,
                          letterSpacing: -0.4,
                        ),
                      ),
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
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _TrafficLegendRow(
                dotColor: cx.accent,
                label: '↓',
                value: downUnit.value,
                unit: downUnit.unit,
                weight: FontWeight.w600,
              ),
              const SizedBox(height: 4),
              _TrafficLegendRow(
                dotColor: cx.accent2.withValues(alpha: 0.85),
                label: '↑',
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
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            Text(label, style: context.text(size: 11, color: cx.text3)),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 3,
          children: [
            Text(
              value,
              style: context.text(size: 11, weight: weight, mono: true),
            ),
            Text(unit, style: context.text(size: 11, color: cx.text3)),
          ],
        ),
      ],
    );
  }
}
