part of 'control_view.dart';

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
        final padded = SizedBox.square(
          dimension: AppScope.of(context).isAndroid ? 48 : widget.size + 8,
          child: Center(child: icon),
        );
        if (widget.tooltip == null) return padded;
        return Tooltip(message: widget.tooltip!, child: padded);
      },
    );
  }
}

String _exitRegion(AppController c, String prompt) {
  if (c.proxyRestoreRequired) return '系统代理待还原';
  if (c.cleanupPending) return '内核退出待确认';
  if (c.vpnUnconfirmed) return 'VPN 状态待确认';
  if (c.checkingExitIp) return '正在探测出口';
  if (c.exitIpInfo case final exit?) return exit.region;
  if (c.webReconnecting) return '正在重连';
  return c.exitIpError ?? (c.running ? prompt : '内核未运行');
}

class _WideHero extends _TrafficPanel {
  const _WideHero();

  @override
  Widget buildPanel(BuildContext context, AppController c) {
    final cx = context.cx;
    final down = formatSpeed(c.running ? c.downSpeed : 0);
    final up = formatSpeed(c.running ? c.upSpeed : 0);
    final exit = c.exitIpInfo;
    final ipText = c.checkingExitIp ? '检测中...' : (exit?.ip ?? '—');
    final regionText = _exitRegion(c, '点击刷新检测出口');
    // On a tablet the refresh target extends into the surrounding space.
    // Its extra height must not push the region or the chart down.
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = math.max(22.0, scaler.scale(16) * 1.5);
    final extra = c.isAndroid
        ? math.max(0.0, (kMinInteractiveDimension - lineHeight) / 2)
        : 0.0;

    return GlassCard(
      padding: EdgeInsets.fromLTRB(16, 16 - extra, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final exitInfo = Stack(
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: extra + lineHeight + 2),
                    child: Text(
                      regionText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text(
                        size: 11,
                        color: cx.text3,
                        height: 1.5,
                      ),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      StatusOrb(on: c.isAndroid ? c.proxyMasterOn : c.running),
                      const SizedBox(width: 8),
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
                            height: 1.5,
                          ),
                        ),
                      ),
                      if (!c.isAndroid) const SizedBox(width: 8),
                      _RefreshAction(
                        spinning: c.checkingExitIp,
                        onTap: c.canCheckExit ? c.checkExitIp : null,
                        size: 14,
                        tooltip: '重新检测出口',
                      ),
                    ],
                  ),
                ],
              );
              final speeds = Wrap(
                spacing: 16,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  _SpeedBlock(
                    label: '↓ 下载',
                    value: down.value,
                    unit: down.unit,
                  ),
                  _SpeedBlock(label: '↑ 上传', value: up.value, unit: up.unit),
                ],
              );
              final scale = scaler.scale(20) / 20;
              if (constraints.maxWidth <= 470 * math.max(1.0, scale)) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [exitInfo, speeds],
                );
              }
              return Row(
                spacing: 16,
                children: [
                  Expanded(child: exitInfo),
                  Padding(
                    padding: EdgeInsets.only(top: extra),
                    child: speeds,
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
  });

  final String label;
  final String value;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: context.text(size: 11, color: cx.text3, height: 1.5),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              style: context.text(
                size: 20,
                weight: FontWeight.w600,
                mono: true,
                height: 1.4,
              ),
            ),
            const SizedBox(width: 2),
            Text(
              unit,
              style: context.text(
                size: 11,
                color: cx.text3,
                mono: true,
                height: 1.5,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MobileHeroChart extends _TrafficPanel {
  const _MobileHeroChart({this.height = 108});

  final double height;

  @override
  Widget buildPanel(BuildContext context, AppController c) {
    final cx = context.cx;
    final down = formatSpeed(c.running ? c.downSpeed : 0);
    final up = formatSpeed(c.running ? c.upSpeed : 0);
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(LucideIcons.gauge, size: 16, color: cx.text2),
                  Text(
                    '网络速度',
                    style: context.text(size: 12, weight: FontWeight.w600),
                  ),
                ],
              ),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  _MobileSpeed(speed: up, upload: true),
                  _MobileSpeed(speed: down, upload: false),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: height,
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

class _MobileSpeed extends StatelessWidget {
  const _MobileSpeed({required this.speed, required this.upload});

  final ValueUnit speed;
  final bool upload;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final style = context.text(size: 11, mono: true);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(upload ? '↑ ' : '↓ ', style: style.copyWith(color: cx.text2)),
        Text(
          speed.value,
          style: style.copyWith(
            fontWeight: upload ? FontWeight.w500 : FontWeight.w600,
          ),
        ),
        const SizedBox(width: 3),
        Text(speed.unit, style: style.copyWith(color: cx.text3)),
      ],
    );
  }
}
