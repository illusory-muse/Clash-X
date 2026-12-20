import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class GlassCard extends StatefulWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 16,
    this.active = false,
    this.onTap,
    this.hoverable = false,
    this.color,
    this.borderColor,
    this.boxShadow,
    this.margin,
    this.width,
    this.height,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool active;
  final VoidCallback? onTap;
  final bool hoverable;
  final Color? color;
  final Color? borderColor;
  final List<BoxShadow>? boxShadow;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;

  @override
  State<GlassCard> createState() => _GlassCardState();
}

class _GlassCardState extends State<GlassCard> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final interactive = widget.onTap != null || widget.hoverable;
    final hovered = interactive && (_hover || _pressed);
    final bg =
        widget.color ??
        (widget.active || hovered ? cx.glassCardHover : cx.glassCard);
    final border =
        widget.borderColor ?? (widget.active ? cx.accent : cx.borderSoft);
    final defaultShadow = widget.active
        ? [
            BoxShadow(
              color: cx.accentGlow,
              blurRadius: 20,
              spreadRadius: -6,
              offset: const Offset(0, 6),
            ),
          ]
        : hovered
        ? [
            BoxShadow(
              color: const Color(0x140F172A),
              blurRadius: 18,
              spreadRadius: -4,
              offset: const Offset(0, 5),
            ),
          ]
        : cx.isDark
        ? [
            BoxShadow(
              color: const Color(0x6B000000),
              blurRadius: 18,
              spreadRadius: -4,
              offset: const Offset(0, 4),
            ),
          ]
        : [
            BoxShadow(
              color: const Color(0x0D0F172A),
              blurRadius: 10,
              spreadRadius: -2,
              offset: const Offset(0, 2),
            ),
          ];

    Widget content = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      width: widget.width,
      height: widget.height,
      margin: widget.margin,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: cx.isDark ? null : bg,
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(color: border, width: 1),
        boxShadow: [
          ...widget.boxShadow ?? defaultShadow,
          if (widget.active)
            BoxShadow(
              color: cx.accent.withValues(alpha: 0.55),
              blurRadius: 0,
              spreadRadius: 0.8,
            ),
        ],
        gradient: cx.isDark
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.alphaBlend(
                    Colors.white.withValues(
                      alpha: hovered || widget.active ? 0.07 : 0.045,
                    ),
                    bg,
                  ),
                  bg,
                ],
              )
            : null,
      ),
      transformAlignment: Alignment.center,
      transform: hovered && !_pressed
          ? Matrix4.diagonal3Values(1.008, 1.008, 1)
          : Matrix4.identity(),
      child: widget.child,
    );

    if (widget.onTap != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        child: content,
      );
    }
    if (interactive) {
      content = MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() {
          _hover = false;
          _pressed = false;
        }),
        child: content,
      );
    }
    return content;
  }
}
