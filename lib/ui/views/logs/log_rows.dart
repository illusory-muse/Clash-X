import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SelectedContent;

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';

Color _logColor(CxColors palette, String level) => switch (level) {
  'ERROR' => palette.bad,
  'WARN' => palette.warn,
  _ => palette.good,
};

class _LogRowSelection extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final fields = [
      for (final child in selectables)
        if (child.getSelectedContent() case final part?
            when part.plainText.isNotEmpty)
          part.plainText,
    ];
    if (fields.isEmpty) return null;
    return SelectedContent(plainText: '${fields.join(' ')}\n');
  }
}

class DesktopLogRow extends StatefulWidget {
  const DesktopLogRow({super.key, required this.entry});
  final LogEntry entry;

  @override
  State<DesktopLogRow> createState() => _DesktopLogRowState();
}

class _DesktopLogRowState extends State<DesktopLogRow> {
  final _selection = _LogRowSelection();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final cx = context.cx;
    final style = context.text(
      size: 11.5,
      mono: true,
      color: cx.codeFg,
      height: 1.65,
    );
    return SelectionContainer(
      delegate: _selection,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              entry.time,
              style: style.copyWith(color: cx.codeFg.withValues(alpha: 0.55)),
            ),
            SizedBox(
              // 5ch of the 11.5 px monospace face (0.6 em per glyph).
              width: 34.5 * MediaQuery.textScalerOf(context).scale(11.5) / 11.5,
              child: Text(
                entry.level,
                maxLines: 1,
                softWrap: false,
                style: style.copyWith(
                  fontWeight: FontWeight.w600,
                  color: _logColor(CxColors.dark, entry.level),
                ),
              ),
            ),
            Expanded(child: Text(entry.message, style: style)),
          ],
        ),
      ),
    );
  }
}

class MobileLogRow extends StatelessWidget {
  const MobileLogRow({super.key, required this.entry, required this.first});

  final LogEntry entry;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final dot = _logColor(CxColors.light, entry.level);
    final text = switch (entry.level) {
      'ERROR' => const Color(0xFFDC2626),
      'WARN' => const Color(0xFFD97706),
      _ => const Color(0xFF059669),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: first ? null : Border(top: BorderSide(color: cx.borderSoft)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.only(top: 6),
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  entry.message,
                  style: context.text(size: 11.5, height: 1.4),
                ),
                Row(
                  spacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: dot.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        entry.level,
                        style: context.text(
                          size: 11,
                          weight: FontWeight.w600,
                          color: cx.isDark ? _logColor(cx, entry.level) : text,
                          mono: true,
                        ),
                      ),
                    ),
                    Text(
                      entry.time,
                      style: context.text(
                        size: 11,
                        color: cx.text3,
                        mono: true,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
