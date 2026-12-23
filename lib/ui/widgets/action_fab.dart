import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class ActionFab extends StatefulWidget {
  const ActionFab({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 48,
    this.busy = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;
  final bool busy;

  @override
  State<ActionFab> createState() => _ActionFabState();
}

class _ActionFabState extends State<ActionFab> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final accent = context.cx.accent;
    final iconSize = widget.size * 0.4;
    final disabled = widget.onTap == null || widget.busy;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: disabled ? MouseCursor.defer : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTapDown: disabled ? null : (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTapUp: (_) => setState(() => _pressed = false),
          onTap: disabled ? null : widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : (_hover && !disabled ? 1.05 : 1.0),
            duration: const Duration(milliseconds: 150),
            child: Container(
              width: widget.size,
              height: widget.size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: widget.onTap == null ? context.cx.text3 : accent,
                shape: BoxShape.circle,
              ),
              child: widget.busy
                  ? SizedBox.square(
                      dimension: iconSize,
                      child: const CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Icon(widget.icon, size: iconSize, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}
