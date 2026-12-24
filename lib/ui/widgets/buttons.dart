import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class SoftIconButton extends StatelessWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.size = 28,
    this.touchPadding = 0,
    this.iconSize = 14,
    this.bg,
    this.hoverBg,
    this.fg,
    this.radius = 8,
    this.border,
    this.tooltip,
    this.danger = false,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double touchPadding;
  final double iconSize;
  final Color? bg;
  final Color? hoverBg;
  final Color? fg;
  final double radius;
  final BoxBorder? border;
  final String? tooltip;
  final bool danger;
  final bool active;

  Widget _icon(BuildContext context, bool hover) {
    final cx = context.cx;
    final background = active
        ? cx.accentSoft
        : (hover && !danger ? hoverBg : null) ?? bg ?? cx.glassSubtle;
    final foreground = hover && danger
        ? cx.bad
        : active
        ? cx.accent
        : hover
        ? cx.text1
        : fg ?? cx.text2;
    return Padding(
      padding: EdgeInsets.all(touchPadding),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: background,
          border: border,
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Center(
          child: Icon(icon, size: iconSize, color: foreground),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final child = onTap == null
        ? _icon(context, false)
        : HoverRegion(onTap: onTap, builder: _icon);
    return tooltip == null ? child : Tooltip(message: tooltip!, child: child);
  }
}

class PrimaryButton extends StatefulWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.height = 34,
    this.touchPadding = 0,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
    this.enabled = true,
    this.disabledColors,
    this.iconGap = 5,
    this.textWeight = FontWeight.w600,
    this.textHeight,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double height;
  final double touchPadding;
  final EdgeInsetsGeometry padding;
  final bool enabled;
  final ({Color background, Color foreground})? disabledColors;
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
    final disabled = widget.enabled ? null : widget.disabledColors;
    final labelColor = disabled?.foreground ?? Colors.white;
    return MouseRegion(
      cursor: widget.enabled && widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled
            ? (_) => setState(() => _pressed = true)
            : null,
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.enabled ? widget.onTap : null,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: widget.touchPadding),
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
                    : disabled?.background ?? cx.accent.withValues(alpha: 0.45),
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
                    Icon(widget.icon, size: 14, color: labelColor),
                    SizedBox(width: widget.iconGap),
                  ],
                  Text(
                    widget.label,
                    style: context.text(
                      size: 12,
                      weight: widget.textWeight,
                      color: labelColor,
                      height: widget.textHeight,
                    ),
                  ),
                ],
              ),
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
    this.touchPadding = 0,
    this.bg,
    this.fg,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
    this.border = true,
    this.iconGap = 5,
    this.textWeight = FontWeight.w500,
    this.textHeight,
    this.spinning = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double height;
  final double touchPadding;
  final Color? bg;
  final Color? fg;
  final EdgeInsetsGeometry padding;
  final bool border;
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
    final bg = widget.bg ?? cx.glassCard;
    final fg = widget.fg ?? (_hover ? cx.text1 : cx.text2);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: widget.touchPadding),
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
      ),
    );
  }
}

/// Handles hover and opaque tap targets without owning the control’s styling.
class HoverRegion extends StatefulWidget {
  const HoverRegion({super.key, required this.builder, required this.onTap});

  final Widget Function(BuildContext context, bool hover) builder;
  final VoidCallback? onTap;

  @override
  State<HoverRegion> createState() => _HoverRegionState();
}

class _HoverRegionState extends State<HoverRegion> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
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
