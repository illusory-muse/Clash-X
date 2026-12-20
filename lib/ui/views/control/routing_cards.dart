part of '../control_view.dart';

class _DesktopControls extends StatelessWidget {
  const _DesktopControls();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final supported = c.supportsSystemProxy;
    return _CardRow(
      minHeight: 104,
      children: [
        _SwitchCard(
          icon: LucideIcons.shieldCheck,
          title: '虚拟网卡',
          detail: '代理全部流量',
          value: c.tunActive,
          onChanged: c.masterBusy ? null : c.setTun,
        ),
        Opacity(
          opacity: supported ? 1 : 0.72,
          child: _SwitchCard(
            icon: LucideIcons.laptop,
            title: '系统代理',
            detail: supported ? '127.0.0.1:${c.mixedPort}' : '仅在桌面客户端可用',
            mono: supported,
            value: c.systemProxyActive,
            onChanged: supported && !c.masterBusy ? c.setSystemProxy : null,
          ),
        ),
        const _ModeCard(),
      ],
    );
  }
}

class _SwitchCard extends StatelessWidget {
  const _SwitchCard({
    required this.icon,
    required this.title,
    required this.detail,
    required this.value,
    required this.onChanged,
    this.mono = false,
  });

  final IconData icon;
  final String title;
  final String detail;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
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
                  color: value ? cx.accent : cx.glassSubtle,
                  shape: BoxShape.circle,
                  boxShadow: value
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
                  color: value ? Colors.white : cx.text2,
                ),
              ),
              MacSwitch(value: value, onChanged: onChanged),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(
                title,
                style: context.text(size: 13, weight: FontWeight.w600),
              ),
              Text(
                detail,
                style: context.text(size: 11, color: cx.text3, mono: mono),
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
    const modes = [
      SegItem(value: 'rule', label: '规则'),
      SegItem(value: 'global', label: '全局'),
      SegItem(value: 'direct', label: '直连'),
    ];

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
                    label: m.label,
                    selected: mode == m.value,
                    onTap: () => c.setMode(m.value),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return GlassCard(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '出站模式',
                style: context.text(size: 13, weight: FontWeight.w600),
              ),
              Flexible(
                child: Text(
                  desc,
                  style: context.text(size: 11, color: cx.text3),
                ),
              ),
            ],
          ),
          AppleSegmented<String>(
            items: modes,
            value: mode,
            onChanged: c.setMode,
            height: 30,
          ),
        ],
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
                      : cx.accentSoft.withValues(alpha: 0)),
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
