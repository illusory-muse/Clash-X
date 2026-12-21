import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class SoftIconButton extends StatefulWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.size = 28,
    this.iconSize = 14,
    this.bg,
    this.hoverBg,
    this.fg,
    this.radius = 8,
    this.border,
    this.tooltip,
    this.danger = false,
    this.active = false,
    this.padding = EdgeInsets.zero,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final Color? bg;
  final Color? hoverBg;
  final Color? fg;
  final double radius;
  final BoxBorder? border;
  final String? tooltip;
  final bool danger;
  final bool active;
  final EdgeInsetsGeometry padding;

  @override
  State<SoftIconButton> createState() => _SoftIconButtonState();
}

class _SoftIconButtonState extends State<SoftIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    Color bg = widget.bg ?? cx.glassSubtle;
    Color fg = widget.fg ?? cx.text2;
    if (widget.active) {
      bg = cx.accentSoft;
      fg = cx.accent;
    }
    if (_hover) {
      if (widget.danger) {
        fg = cx.bad;
      } else if (widget.active) {
        fg = cx.accent;
      } else {
        fg = cx.text1;
        if (widget.hoverBg != null) bg = widget.hoverBg!;
      }
    }
    Widget child = AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: widget.size,
      height: widget.size,
      padding: widget.padding == EdgeInsets.zero ? EdgeInsets.zero : null,
      decoration: BoxDecoration(
        color: bg,
        border: widget.border,
        borderRadius: BorderRadius.circular(widget.radius),
      ),
      child: Center(
        child: Icon(widget.icon, size: widget.iconSize, color: fg),
      ),
    );
    if (widget.onTap != null) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: child,
        ),
      );
    }
    if (widget.tooltip != null) {
      child = Tooltip(message: widget.tooltip!, child: child);
    }
    return child;
  }
}

class PrimaryButton extends StatefulWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.height = 34,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
    this.enabled = true,
    this.iconGap = 5,
    this.textWeight = FontWeight.w600,
    this.textHeight,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double height;
  final EdgeInsetsGeometry padding;
  final bool enabled;
  final double iconGap;
  final FontWeight textWeight;
  final double? textHeight;

  @override
  State<PrimaryButton> createState() => _PrimaryButtonState();
}

class _PrimaryButtonState extends State<PrimaryButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: widget.enabled && widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedScale(
          scale: _pressed ? 0.96 : 1.0,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: widget.height,
            padding: widget.padding,
            decoration: BoxDecoration(
              color: widget.enabled
                  ? cx.accent
                  : cx.accent.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
              boxShadow: widget.enabled
                  ? [
                      BoxShadow(
                        color: cx.accent.withValues(alpha: 0.28),
                        blurRadius: 10,
                        spreadRadius: -3,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(widget.icon, size: 14, color: Colors.white),
                  SizedBox(width: widget.iconGap),
                ],
                Text(
                  widget.label,
                  style: context.text(
                    size: 12,
                    weight: widget.textWeight,
                    color: Colors.white,
                    height: widget.textHeight,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SoftButton extends StatefulWidget {
  const SoftButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.height = 34,
    this.bg,
    this.fg,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
    this.border = true,
    this.active = false,
    this.iconGap = 5,
    this.textWeight = FontWeight.w500,
    this.textHeight,
    this.spinning = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double height;
  final Color? bg;
  final Color? fg;
  final EdgeInsetsGeometry padding;
  final bool border;
  final bool active;
  final double iconGap;
  final FontWeight textWeight;
  final double? textHeight;
  final bool spinning;

  @override
  State<SoftButton> createState() => _SoftButtonState();
}

class _SoftButtonState extends State<SoftButton>
    with SingleTickerProviderStateMixin {
  bool _hover = false;
  late final AnimationController _spin;

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    );
    if (widget.spinning) _spin.repeat();
  }

  @override
  void didUpdateWidget(covariant SoftButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spinning == oldWidget.spinning) return;
    if (widget.spinning) {
      _spin.repeat();
    } else {
      _spin.stop();
      _spin.value = 0;
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final bg = widget.active ? cx.accentSoft : (widget.bg ?? cx.glassCard);
    final fg = widget.active
        ? cx.accent
        : (widget.fg ?? (_hover ? cx.text1 : cx.text2));
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: widget.height,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: widget.border ? Border.all(color: cx.borderSoft) : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.icon != null) ...[
                RotationTransition(
                  turns: widget.spinning
                      ? _spin
                      : const AlwaysStoppedAnimation(0),
                  child: Icon(widget.icon, size: 14, color: fg),
                ),
                SizedBox(width: widget.iconGap),
              ],
              Text(
                widget.label,
                style: context.text(
                  size: 12,
                  weight: widget.textWeight,
                  color: fg,
                  height: widget.textHeight,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Smooth hover region used for many small icon-only controls.
class HoverRegion extends StatefulWidget {
  const HoverRegion({
    super.key,
    required this.builder,
    this.onTap,
    this.cursor = SystemMouseCursors.click,
  });

  final Widget Function(BuildContext context, bool hover) builder;
  final VoidCallback? onTap;
  final MouseCursor cursor;

  @override
  State<HoverRegion> createState() => _HoverRegionState();
}

class _HoverRegionState extends State<HoverRegion> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap == null ? MouseCursor.defer : widget.cursor,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: widget.builder(context, _hover),
      ),
    );
  }
}
