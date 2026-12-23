part of 'control_view.dart';

class _VpnFab extends StatefulWidget {
  const _VpnFab({required this.controller});

  final AppController controller;

  @override
  State<_VpnFab> createState() => _VpnFabState();
}

class _VpnFabState extends State<_VpnFab> {
  static const _size = 48.0;
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = widget.controller;
    final on = c.proxyMasterOn;
    final busy = c.masterBusy;
    final highlight = !on;
    final bg = highlight ? cx.accent : cx.glassSubtle;
    final fg = highlight ? Colors.white : cx.text3;
    final icon = busy
        ? SizedBox(
            width: _size * 0.4,
            height: _size * 0.4,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(fg),
            ),
          )
        : Icon(
            c.vpnUnconfirmed
                ? LucideIcons.refreshCw
                : on
                ? LucideIcons.power
                : LucideIcons.play,
            size: _size * 0.4,
            color: fg,
          );
    final tooltip = busy ? '处理中...' : c.powerAction;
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
          onTap: c.canTogglePower ? c.togglePower : null,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : (_hover ? 1.05 : 1.0),
            duration: const Duration(milliseconds: 150),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: _size,
              height: _size,
              decoration: BoxDecoration(
                color: bg,
                shape: BoxShape.circle,
                border: highlight ? null : Border.all(color: cx.borderSoft),
                boxShadow: highlight
                    ? null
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
