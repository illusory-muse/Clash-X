import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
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

class SoftIconButton extends StatefulWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.size = 28,
    this.iconSize = 14,
    this.bg,
    this.fg,
    this.radius = 8,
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
  final Color? fg;
  final double radius;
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
      }
    }
    Widget child = AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: widget.size,
      height: widget.size,
      padding: widget.padding == EdgeInsets.zero ? EdgeInsets.zero : null,
      decoration: BoxDecoration(
        color: bg,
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

class MacSwitch extends StatelessWidget {
  const MacSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.scale = 1.0,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final width = 42.0 * scale;
    final height = 24.0 * scale;
    final thumb = 18.0 * scale;
    final offset = 3.0 * scale;
    final travel = width - thumb - offset * 2;
    return MouseRegion(
      cursor: onChanged != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: value
                ? cx.accent
                : (cx.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.10)
                      : const Color.fromRGBO(15, 23, 42, 0.11)),
            borderRadius: BorderRadius.circular(999),
            boxShadow: value
                ? [
                    BoxShadow(
                      color: cx.accentGlow,
                      blurRadius: 10,
                      spreadRadius: -2,
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                left: value ? offset + travel : offset,
                top: offset,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: thumb,
                  height: thumb,
                  decoration: BoxDecoration(
                    color: value
                        ? Colors.white
                        : (cx.isDark
                              ? const Color.fromRGBO(203, 213, 225, 0.55)
                              : const Color.fromRGBO(255, 255, 255, 0.94)),
                    shape: BoxShape.circle,
                    boxShadow: value
                        ? const [
                            BoxShadow(
                              color: Color(0x2E000000),
                              blurRadius: 3,
                              offset: Offset(0, 1),
                            ),
                          ]
                        : [
                            BoxShadow(
                              color: cx.isDark
                                  ? Colors.transparent
                                  : const Color(0x1F000000),
                              blurRadius: 2,
                              offset: const Offset(0, 1),
                            ),
                          ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SegItem<T> {
  const SegItem({required this.value, required this.label, this.icon});
  final T value;
  final String label;
  final IconData? icon;
}

class AppleSegmented<T> extends StatelessWidget {
  const AppleSegmented({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.height = 32,
    this.textSize = 12,
    this.compact = false,
  });

  final List<SegItem<T>> items;
  final T value;
  final ValueChanged<T> onChanged;
  final double height;
  final double textSize;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: cx.glassSubtle,
        borderRadius: BorderRadius.circular(compact ? 9 : 10),
        border: Border.all(color: cx.borderSoft, width: 1),
      ),
      child: Row(
        children: [
          for (final item in items)
            Expanded(
              child: _SegButton<T>(
                item: item,
                selected: item.value == value,
                height: height,
                textSize: textSize,
                onTap: () => onChanged(item.value),
              ),
            ),
        ],
      ),
    );
  }
}

class _SegButton<T> extends StatelessWidget {
  const _SegButton({
    required this.item,
    required this.selected,
    required this.height,
    required this.textSize,
    required this.onTap,
  });

  final SegItem<T> item;
  final bool selected;
  final double height;
  final double textSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? cx.glassCardHover : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (item.icon != null) ...[
                Icon(
                  item.icon,
                  size: 13,
                  color: selected ? cx.text1 : cx.text2,
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: textSize,
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? cx.text1 : cx.text2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PillTabs<T> extends StatelessWidget {
  const PillTabs({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    this.textSize = 12,
  });

  final List<SegItem<T>> items;
  final T value;
  final ValueChanged<T> onChanged;
  final EdgeInsetsGeometry padding;
  final double textSize;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: cx.glassSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cx.borderSoft, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in items)
            _PillButton<T>(
              item: item,
              selected: item.value == value,
              padding: padding,
              textSize: textSize,
              onTap: () => onChanged(item.value),
            ),
        ],
      ),
    );
  }
}

class _PillButton<T> extends StatefulWidget {
  const _PillButton({
    required this.item,
    required this.selected,
    required this.padding,
    required this.textSize,
    required this.onTap,
  });

  final SegItem<T> item;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final double textSize;
  final VoidCallback onTap;

  @override
  State<_PillButton<T>> createState() => _PillButtonState<T>();
}

class _PillButtonState<T> extends State<_PillButton<T>> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: widget.selected
                ? cx.glassCardHover
                : (_hover
                    ? cx.glassSubtle
                    : cx.glassCardHover.withValues(alpha: 0)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            widget.item.label,
            style: context.text(
              size: widget.textSize,
              weight: widget.selected ? FontWeight.w600 : FontWeight.w500,
              color: widget.selected ? cx.text1 : cx.text2,
            ),
          ),
        ),
      ),
    );
  }
}

/// Pill chips used for group selectors and filter chips.
class CxChip extends StatefulWidget {
  const CxChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
    this.leading,
    this.accentStyle = false,
    this.selectedColor,
    this.unselectedColor,
    this.selectedTextColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;
  final Widget? leading;
  final bool accentStyle;
  final Color? selectedColor;
  final Color? unselectedColor;
  final Color? selectedTextColor;
  final EdgeInsetsGeometry padding;

  @override
  State<CxChip> createState() => _CxChipState();
}

class _CxChipState extends State<CxChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final selected = widget.selected;
    final selectedBg =
        widget.selectedColor ??
        (widget.accentStyle ? cx.accent : cx.glassCardHover);
    final selectedBorder = widget.selectedColor ?? cx.accent;
    final bg = selected
        ? selectedBg
        : (widget.unselectedColor ??
              (widget.accentStyle
                  ? (_hover ? cx.glassCardHover : cx.glassCard)
                  : selectedBg.withValues(alpha: 0)));
    final fg = selected
        ? (widget.selectedTextColor ??
              (widget.accentStyle ? Colors.white : cx.text1))
        : cx.text2;
    final borderColor = selected
        ? selectedBorder
        : (widget.accentStyle
              ? cx.borderSoft
              : selectedBorder.withValues(alpha: 0));
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: borderColor, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.leading != null) ...[
                widget.leading!,
                const SizedBox(width: 6),
              ],
              Text(
                widget.label,
                style: context.text(
                  size: 12,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 4),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class SignalBars extends StatelessWidget {
  const SignalBars({super.key, required this.delay, this.testing = false});

  final int? delay;
  final bool testing;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final ms = delay;
    int level = 0;
    Color color = cx.text3;
    if (ms != null && ms > 0) {
      level = ms < 100 ? 3 : (ms < 250 ? 2 : 1);
      color = latencyColor(cx, ms);
    } else if (ms == 0) {
      color = cx.bad;
    }
    return SizedBox(
      height: 12,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Container(
              width: 3,
              height: const [5.0, 8.0, 12.0][i],
              decoration: BoxDecoration(
                color: i < level ? color : cx.borderStrong,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Color latencyColor(CxColors cx, int ms) {
  if (ms <= 0) return cx.bad;
  if (ms < 140) return cx.good;
  if (ms < 320) return cx.warn;
  return cx.bad;
}

class StatusOrb extends StatelessWidget {
  const StatusOrb({super.key, required this.on, this.size = 8});

  final bool on;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    if (!on) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: cx.text3.withValues(alpha: 0.55),
          shape: BoxShape.circle,
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: cx.good,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: cx.good.withValues(alpha: 0.45),
            blurRadius: 10,
            spreadRadius: 2,
          ),
        ],
      ),
    );
  }
}

class CxInput extends StatelessWidget {
  const CxInput({
    super.key,
    required this.controller,
    this.hint,
    this.prefixIcon,
    this.suffix,
    this.obscure = false,
    this.onSubmitted,
    this.onChanged,
    this.autofocus = false,
    this.mono = false,
    this.fontSize = 12,
    this.height,
    this.filled = true,
  });

  final TextEditingController controller;
  final String? hint;
  final IconData? prefixIcon;
  final Widget? suffix;
  final bool obscure;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final bool mono;
  final double fontSize;
  final double? height;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final field = TextField(
      controller: controller,
      obscureText: obscure,
      autofocus: autofocus,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      cursorColor: cx.accent,
      style: context.text(
        size: mono ? 12 : fontSize,
        color: cx.text1,
        mono: mono,
        weight: FontWeight.w500,
      ),
      decoration: InputDecoration(
        isDense: true,
        filled: filled,
        fillColor: filled ? cx.glassCard : Colors.transparent,
        hintText: hint,
        hintStyle: context.text(size: fontSize, color: cx.text3),
        prefixIcon: prefixIcon == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(left: 10, right: 6),
                child: Icon(prefixIcon, size: 14, color: cx.text3),
              ),
        prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        suffixIcon: suffix,
        suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        contentPadding: prefixIcon == null
            ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
            : const EdgeInsets.fromLTRB(0, 10, 12, 10),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.borderSoft, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.accent, width: 1.2),
        ),
      ),
    );
    if (height == null) return field;
    return SizedBox(height: height, child: field);
  }
}

/// Search input that keeps its own controller stable across parent rebuilds.
class CxSearchField extends StatefulWidget {
  const CxSearchField({
    super.key,
    required this.value,
    required this.onChanged,
    this.hint,
    this.autofocus = false,
    this.filled = true,
    this.suffix,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String? hint;
  final bool autofocus;
  final bool filled;
  final Widget? suffix;

  @override
  State<CxSearchField> createState() => _CxSearchFieldState();
}

class _CxSearchFieldState extends State<CxSearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(covariant CxSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CxInput(
      controller: _controller,
      hint: widget.hint,
      prefixIcon: LucideIcons.search,
      autofocus: widget.autofocus,
      filled: widget.filled,
      onChanged: widget.onChanged,
      suffix: widget.suffix,
    );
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
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final double height;
  final EdgeInsetsGeometry padding;
  final bool enabled;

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
                  const SizedBox(width: 5),
                ],
                Text(
                  widget.label,
                  style: context.text(
                    size: 12,
                    weight: FontWeight.w600,
                    color: Colors.white,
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

  @override
  State<SoftButton> createState() => _SoftButtonState();
}

class _SoftButtonState extends State<SoftButton> {
  bool _hover = false;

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
            border: Border.all(
              color: widget.border ? cx.borderSoft : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 14, color: fg),
                const SizedBox(width: 5),
              ],
              Text(
                widget.label,
                style: context.text(
                  size: 12,
                  weight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<T?> showGlassDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool dismissible = true,
  double maxWidth = 420,
}) {
  final cx = context.cx;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: false,
    barrierLabel: 'dialog',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return Stack(
        children: [
          Positioned.fill(
            child: FadeTransition(
              opacity: curved,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: dismissible
                    ? () => Navigator.of(dialogContext).pop()
                    : null,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                  child: Container(
                    color: cx.isDark
                        ? const Color.fromRGBO(0, 0, 0, 0.52)
                        : const Color.fromRGBO(15, 23, 42, 0.40),
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: FadeTransition(
                  opacity: curved,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
                    child: Material(
                      color: Colors.transparent,
                      child: Container(
                        decoration: BoxDecoration(
                          color: cx.isDark
                              ? const Color(0xFF1D212B)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: cx.borderSoft),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: cx.isDark ? 0.6 : 0.24,
                              ),
                              blurRadius: 44,
                              spreadRadius: -8,
                              offset: const Offset(0, 18),
                            ),
                          ],
                        ),
                        child: builder(dialogContext),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// Keeps the base page mounted underneath and slides an overlay page in from
/// the right. Used for desktop/web secondary pages (profile editor).
class CxSlideOverlay extends StatefulWidget {
  const CxSlideOverlay({
    super.key,
    required this.child,
    required this.overlay,
    this.overlayKey,
  });

  final Widget child;
  final Widget? overlay;
  final Object? overlayKey;

  @override
  State<CxSlideOverlay> createState() => _CxSlideOverlayState();
}

class _CxSlideOverlayState extends State<CxSlideOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 230),
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  Widget? _overlay;
  Object? _overlayKey;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    if (widget.overlay != null) {
      _overlay = widget.overlay;
      _overlayKey = widget.overlayKey;
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant CxSlideOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.overlay != null) {
      final keyChanged =
          oldWidget.overlay == null || oldWidget.overlayKey != widget.overlayKey;
      _overlay = widget.overlay;
      _overlayKey = widget.overlayKey;
      _closing = false;
      if (keyChanged) {
        _controller.forward(from: 0);
      }
    } else if (oldWidget.overlay != null && _overlay != null) {
      _closing = true;
      _controller.reverse().whenComplete(() {
        if (!mounted || !_closing) return;
        setState(() {
          _overlay = null;
          _overlayKey = null;
          _closing = false;
        });
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final overlay = _overlay;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (overlay != null)
          AnimatedBuilder(
            animation: _curve,
            child: KeyedSubtree(
              key: ValueKey<Object?>(_overlayKey),
              child: overlay,
            ),
            builder: (context, child) {
              final t = _curve.value;
              return FractionalTranslation(
                translation: Offset(1 - t, 0),
                child: IgnorePointer(ignoring: t < 0.999, child: child),
              );
            },
          ),
      ],
    );
  }
}

class ToastHost extends StatefulWidget {
  const ToastHost({super.key, required this.controller, required this.child});

  final AppController controller;
  final Widget child;

  @override
  State<ToastHost> createState() => _ToastHostState();
}

class _ToastHostState extends State<ToastHost> {
  String? _message;
  Timer? _timer;
  int _lastId = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.toastNotifier.addListener(_onToast);
  }

  @override
  void dispose() {
    widget.controller.toastNotifier.removeListener(_onToast);
    _timer?.cancel();
    super.dispose();
  }

  void _onToast() {
    final data = widget.controller.toastNotifier.value;
    if (data == null || data.id == _lastId) return;
    _lastId = data.id;
    _timer?.cancel();
    setState(() => _message = data.message);
    _timer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _message = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          left: 16,
          right: 16,
          bottom: 26,
          child: IgnorePointer(
            child: Center(
              child: AnimatedSlide(
                offset: _message == null ? const Offset(0, 0.6) : Offset.zero,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: _message == null ? 0 : 1,
                  duration: const Duration(milliseconds: 180),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: cx.text1,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.22),
                          blurRadius: 20,
                          spreadRadius: -4,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Text(
                      _message ?? '',
                      style: context.text(
                        size: 12,
                        weight: FontWeight.w500,
                        color: cx.isDark
                            ? const Color(0xFF0F172A)
                            : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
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

class LucideIcon extends StatelessWidget {
  const LucideIcon(this.icon, {super.key, this.size = 16, this.color});

  final IconData icon;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) =>
      Icon(icon, size: size, color: color ?? context.cx.text2);
}

const IconData cxIconControl = LucideIcons.slidersHorizontal;
const IconData cxIconProxies = LucideIcons.globe;
const IconData cxIconProfiles = LucideIcons.fileCode2;
const IconData cxIconConnections = LucideIcons.arrowLeftRight;
const IconData cxIconLogs = LucideIcons.terminal;
const IconData cxIconHome = LucideIcons.house;
const IconData cxIconTools = LucideIcons.layoutGrid;

/// Bottom offset for mobile FABs inside the body area, which already ends
/// above the floating bottom navigation bar.
const double mobileFabBottom = 12;

/// Direction-aware horizontal slide transition used when switching tabs/pages.
class CxPageSwitcher extends StatefulWidget {
  const CxPageSwitcher({
    super.key,
    required this.pageKey,
    required this.order,
    required this.child,
  });

  final Object pageKey;
  final int order;
  final Widget child;

  @override
  State<CxPageSwitcher> createState() => _CxPageSwitcherState();
}

class _CxPageSwitcherState extends State<CxPageSwitcher>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 240),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _previous = null;
            _previousKey = null;
          });
        }
      });

  Widget? _previous;
  Object? _previousKey;
  int _direction = 1;

  @override
  void didUpdateWidget(covariant CxPageSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pageKey != oldWidget.pageKey) {
      _previous = oldWidget.child;
      _previousKey = oldWidget.pageKey;
      _direction = widget.order >= oldWidget.order ? 1 : -1;
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final previous = _previous;
          final t = previous == null
              ? 1.0
              : Curves.easeOutCubic.transform(_controller.value);
          final current = KeyedSubtree(
            key: ValueKey<Object>(widget.pageKey),
            child: FractionalTranslation(
              translation: Offset(_direction * (1 - t), 0),
              child: widget.child,
            ),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              if (previous != null)
                IgnorePointer(
                  child: FractionalTranslation(
                    translation: Offset(-_direction * t, 0),
                    child: KeyedSubtree(
                      key: ValueKey<Object>(_previousKey!),
                      child: previous,
                    ),
                  ),
                ),
              IgnorePointer(
                ignoring: previous != null && _controller.value < 1.0,
                child: current,
              ),
            ],
          );
        },
      ),
    );
  }
}
