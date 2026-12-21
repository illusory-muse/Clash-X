import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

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
  const SegItem({required this.value, required this.label});
  final T value;
  final String label;
}

class AppleSegmented<T> extends StatelessWidget {
  const AppleSegmented({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.height = 32,
  });

  final List<SegItem<T>> items;
  final T value;
  final ValueChanged<T> onChanged;
  final double height;

  @override
  Widget build(BuildContext context) => _TabStrip(
    children: [
      for (final item in items)
        Expanded(
          child: _TabButton(
            label: item.label,
            selected: item.value == value,
            height: height,
            unselectedWeight: FontWeight.w400,
            textHeight: 16 / 12,
            onTap: () => onChanged(item.value),
          ),
        ),
    ],
  );
}

class PillTabs<T> extends StatelessWidget {
  const PillTabs({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  });

  final List<SegItem<T>> items;
  final T value;
  final ValueChanged<T> onChanged;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => _TabStrip(
    children: [
      for (final item in items)
        _TabButton(
          label: item.label,
          selected: item.value == value,
          padding: padding,
          onTap: () => onChanged(item.value),
        ),
    ],
  );
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: context.cx.glassSubtle,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: context.cx.borderSoft),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: children),
  );
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.padding,
    this.height,
    this.unselectedWeight = FontWeight.w500,
    this.textHeight,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final EdgeInsetsGeometry? padding;
  final double? height;
  final FontWeight unselectedWeight;
  final double? textHeight;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: padding,
          height: height,
          alignment: height == null ? null : Alignment.center,
          decoration: BoxDecoration(
            color: selected ? cx.glassCardHover : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.text(
              size: 12,
              weight: selected ? FontWeight.w600 : unselectedWeight,
              color: selected ? cx.text1 : cx.text2,
              height: textHeight,
            ),
          ),
        ),
      ),
    );
  }
}

class CxChip extends StatelessWidget {
  const CxChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? cx.accent : cx.glassCard,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? cx.accent : cx.borderSoft),
          ),
          child: Text(
            label,
            style: context.text(
              size: 12,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? Colors.white : cx.text2,
            ),
          ),
        ),
      ),
    );
  }
}
