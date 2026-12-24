part of 'control_view.dart';

class _WideControls extends StatelessWidget {
  const _WideControls();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final supported = c.supportsSystemProxy;
    return _CardRow(
      minHeight: 112.5,
      trailing: const _ModeCard(),
      children: c.isAndroid
          ? const [_VpnCard(), _PerAppCard()]
          : [
              _ControlCard(
                icon: LucideIcons.shieldCheck,
                title: '虚拟网卡',
                detail: '代理全部流量',
                active: c.tunActive,
                trailing: MacSwitch(
                  value: c.tunActive,
                  onChanged: c.canSetTun ? c.setTun : null,
                ),
              ),
              Opacity(
                opacity: supported ? 1 : 0.72,
                child: _ControlCard(
                  icon: LucideIcons.laptop,
                  title: '系统代理',
                  detail: c.proxyRestoreRequired
                      ? '待还原'
                      : supported
                      ? '127.0.0.1:${c.mixedPort}'
                      : '仅在桌面客户端可用',
                  mono: supported && !c.proxyRestoreRequired,
                  active: c.systemProxyActive,
                  trailing: MacSwitch(
                    value: c.systemProxyActive,
                    onChanged: c.canSetSystemProxy ? c.setSystemProxy : null,
                  ),
                ),
              ),
            ],
    );
  }
}

class _VpnCard extends StatelessWidget {
  const _VpnCard();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final enabled = c.canTogglePower;
    final on = c.proxyMasterOn;
    final unconfirmed = c.vpnUnconfirmed;
    final recovering = c.cleanupPending || c.reloadRequired;
    final String status;
    final Widget indicator;
    if (c.masterBusy && !recovering) {
      status = '处理中…';
      indicator = const SizedBox.square(
        dimension: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (!enabled || unconfirmed) {
      status = enabled ? '状态待确认' : '等待恢复';
      indicator = Icon(
        LucideIcons.triangleAlert,
        size: 18,
        color: context.cx.bad,
      );
    } else {
      status = on ? '当前已连接' : '当前未连接';
      // The whole card is one switch, including taps on the thumb.
      indicator = MacSwitch(value: on, onChanged: null);
    }
    return Semantics(
      toggled: enabled && !unconfirmed ? on : null,
      button: !enabled || unconfirmed,
      enabled: enabled,
      child: Tooltip(
        message: enabled ? c.powerAction : status,
        excludeFromSemantics: true,
        child: _ControlCard(
          icon: unconfirmed ? LucideIcons.refreshCw : LucideIcons.power,
          title: enabled ? c.powerAction : 'VPN',
          detail: status,
          active: on,
          onTap: enabled ? c.togglePower : null,
          trailing: indicator,
        ),
      ),
    );
  }
}

class _PerAppCard extends StatelessWidget {
  const _PerAppCard();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return ListenableBuilder(
      listenable: c.perApp,
      builder: (context, _) {
        final mode = c.settings.perApp.mode;
        final count = c.settings.perApp.selected.length;
        return Semantics(
          button: true,
          child: _ControlCard(
            icon: cxIconPerApp,
            title: '分应用代理',
            detail: mode == 'all'
                ? '全部应用'
                : '${mode == 'whitelist' ? '白名单' : '黑名单'} · 已选 $count 个应用',
            active: false,
            onTap: () => c.setTab('perapp'),
            trailing: Icon(
              LucideIcons.settings,
              size: 18,
              color: context.cx.text3,
            ),
          ),
        );
      },
    );
  }
}

class _ControlCard extends StatelessWidget {
  const _ControlCard({
    required this.icon,
    required this.title,
    required this.detail,
    required this.active,
    required this.trailing,
    this.onTap,
    this.mono = false,
  });

  final IconData icon;
  final String title;
  final String detail;
  final bool active;
  final Widget trailing;
  final VoidCallback? onTap;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: active ? cx.accent : cx.glassSubtle,
                  shape: BoxShape.circle,
                  boxShadow: active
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
                  icon,
                  size: 16,
                  color: active ? Colors.white : cx.text2,
                ),
              ),
              trailing,
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(
                title,
                style: context.text(
                  size: 12,
                  weight: FontWeight.w600,
                  height: 16 / 12,
                ),
              ),
              Text(
                detail,
                style: context.text(
                  size: 11,
                  color: cx.text3,
                  mono: mono,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({this.mobileBento = false});

  static final _modes = [
    for (final mode in routingModes.entries)
      SegItem(value: mode.key, label: mode.value),
  ];

  final bool mobileBento;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = AppScope.of(context);
    final mode = c.routingMode;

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
            for (final m in _modes)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1.5),
                  child: _ModeRow(
                    label: m.label,
                    selected: mode == m.value,
                    onTap: c.canSetMode ? () => c.setMode(m.value) : null,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    // Keep the desktop appearance, with room above and below each option
    // for a 48 dp touch target on tablets.
    const segmentHeight = 28.0;
    final touchPadding = c.isAndroid
        ? (kMinInteractiveDimension - segmentHeight) / 2
        : 0.0;
    return GlassCard(
      padding: EdgeInsets.fromLTRB(14, 14, 14, 14 - touchPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: 6,
        children: [
          Text(
            '出站模式',
            style: context.text(size: 13, weight: FontWeight.w600, height: 1.5),
          ),
          IgnorePointer(
            ignoring: !c.canSetMode,
            child: AppleSegmented<String>(
              items: _modes,
              value: mode,
              onChanged: c.setMode,
              height: segmentHeight,
              touchPadding: touchPadding,
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeRow extends StatelessWidget {
  const _ModeRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return HoverRegion(
      onTap: onTap,
      builder: (context, hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? cx.accentSoft
              : (hover
                    ? (cx.isDark
                          ? Colors.white.withValues(alpha: 0.05)
                          : const Color(0x0D007AFF))
                    : cx.accentSoft.withValues(alpha: 0)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Text(
              label,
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
    );
  }
}
