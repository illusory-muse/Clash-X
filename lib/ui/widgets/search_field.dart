import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/cx_theme.dart';
import 'buttons.dart';

class DesktopSearchActions extends StatelessWidget {
  static const _height = 30.0;

  const DesktopSearchActions({
    super.key,
    required this.value,
    required this.hint,
    required this.onChanged,
    required this.action,
    this.fieldWidth = 192,
    this.clearable = true,
  });

  final String value;
  final String hint;
  final ValueChanged<String> onChanged;
  final Widget action;
  final double fieldWidth;
  final bool clearable;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: _height,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Flexible(
          child: SizedBox(
            width: fieldWidth,
            child: CxSearchField(
              toolbar: true,
              value: value,
              hint: hint,
              onChanged: onChanged,
              clearable: clearable,
            ),
          ),
        ),
        action,
      ],
    ),
  );
}

/// Search input that keeps its own controller stable across parent rebuilds.
class CxSearchField extends StatefulWidget {
  const CxSearchField({
    super.key,
    required this.value,
    required this.onChanged,
    this.hint,
    this.autofocus = false,
    this.clearable = true,
    this.toolbar = false,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String? hint;
  final bool autofocus;
  final bool clearable;
  final bool toolbar;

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
    final cx = context.cx;
    // A resize can replace this field while an input event is in flight.
    final onChanged = widget.onChanged;
    void update(String value) {
      if (mounted) onChanged(value);
    }

    return TextField(
      controller: _controller,
      autofocus: widget.autofocus,
      onChanged: update,
      cursorColor: cx.accent,
      textAlignVertical: widget.toolbar ? TextAlignVertical.center : null,
      style: context.text(
        size: 12,
        color: cx.text1,
        weight: FontWeight.w500,
        height: widget.toolbar ? 16 / 12 : null,
      ),
      decoration: InputDecoration(
        isDense: true,
        visualDensity: widget.toolbar ? VisualDensity.standard : null,
        filled: true,
        fillColor: cx.glassCard,
        hintText: widget.hint,
        hintStyle: context.text(
          size: 12,
          color: cx.text3,
          height: widget.toolbar ? 16 / 12 : null,
        ),
        prefixIcon: Padding(
          padding: EdgeInsets.only(left: 10, right: widget.toolbar ? 4 : 6),
          child: Icon(LucideIcons.search, size: 14, color: cx.text3),
        ),
        prefixIconConstraints: widget.toolbar
            ? const BoxConstraints(minHeight: DesktopSearchActions._height)
            : const BoxConstraints(),
        suffixIcon: !widget.clearable || widget.value.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(right: 4),
                child: SoftIconButton(
                  icon: LucideIcons.x,
                  size: 24,
                  iconSize: 13,
                  tooltip: '清除搜索',
                  bg: Colors.transparent,
                  onTap: () => update(''),
                ),
              ),
        suffixIconConstraints: const BoxConstraints(),
        contentPadding: widget.toolbar
            ? const EdgeInsets.only(right: 10)
            : const EdgeInsets.fromLTRB(0, 10, 12, 10),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.borderSoft),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.accent, width: 1.2),
        ),
      ),
    );
  }
}

class MobileSearchToolbar extends StatelessWidget {
  const MobileSearchToolbar({
    super.key,
    required this.tabs,
    required this.value,
    required this.hint,
    required this.onChanged,
    required this.onCancel,
  });

  final Widget tabs;
  final String value;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final close = onCancel;
    if (close == null) return tabs;
    final field = _searchRow(close);
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      return Row(
        spacing: 8,
        children: [
          Expanded(child: field),
          Flexible(child: tabs),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [field, tabs],
    );
  }

  Widget _searchRow(VoidCallback onCancel) => Row(
    spacing: 8,
    children: [
      Expanded(
        child: CxSearchField(
          value: value,
          hint: hint,
          onChanged: onChanged,
          autofocus: true,
        ),
      ),
      HoverRegion(
        onTap: onCancel,
        builder: (context, hover) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Text(
            '取消',
            style: context.text(
              color: hover ? context.cx.text1 : context.cx.text2,
            ),
          ),
        ),
      ),
    ],
  );
}
