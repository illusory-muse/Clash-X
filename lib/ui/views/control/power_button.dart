part of '../control_view.dart';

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
