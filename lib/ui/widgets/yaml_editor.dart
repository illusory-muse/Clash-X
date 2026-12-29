import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/styles/atom-one-dark.dart';

import '../../theme/cx_theme.dart';

class YamlEditor extends StatelessWidget {
  const YamlEditor({
    super.key,
    required this.controller,
    this.focusNode,
    this.readOnly = false,
  });

  final CodeLineEditingController controller;
  final FocusNode? focusNode;
  final bool readOnly;

  static final Map<String, TextStyle> _highlightTheme = {
    ...atomOneDarkTheme,
    'root': const TextStyle(
      color: Color(0xFFE2E8F0),
      backgroundColor: Colors.transparent,
    ),
  };

  static Widget _scrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final orientation = switch (details.direction) {
      AxisDirection.down => ScrollbarOrientation.right,
      AxisDirection.up => ScrollbarOrientation.left,
      AxisDirection.right => ScrollbarOrientation.bottom,
      AxisDirection.left => ScrollbarOrientation.top,
    };
    return ScrollbarTheme(
      data: codeScrollbarTheme(),
      child: Scrollbar(
        controller: details.controller,
        thumbVisibility: true,
        scrollbarOrientation: orientation,
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final base = context.text(
      size: 12,
      color: cx.codeFg,
      mono: true,
      height: 1.65,
    );
    final mobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    // re_editor applies hardware Enter/Backspace on mobile even in read-only
    // mode, so preview mode must not take focus there.
    return ExcludeFocus(
      excluding: readOnly && mobile,
      child: CodeEditor(
        controller: controller,
        focusNode: focusNode,
        readOnly: readOnly,
        autofocus: false,
        autocompleteSymbols: false,
        wordWrap: true,
        padding: const EdgeInsets.fromLTRB(10, 12, 14, 12),
        scrollbarBuilder: _scrollbar,
        verticalScrollbarWidth: 6,
        horizontalScrollbarHeight: 6,
        chunkAnalyzer: const NonCodeChunkAnalyzer(),
        leadingDivider: Container(
          key: const ValueKey('yaml-gutter-divider'),
          width: 1,
          color: Colors.white.withValues(alpha: 0.06),
        ),
        indicatorBuilder:
            (context, editingController, chunkController, notifier) =>
                ConstrainedBox(
                  key: const ValueKey('yaml-line-number-gutter'),
                  constraints: const BoxConstraints(minWidth: 38),
                  child: Align(
                    alignment: Alignment.topRight,
                    widthFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 11),
                      child: DefaultCodeLineNumber(
                        controller: editingController,
                        notifier: notifier,
                        minNumberCount: 2,
                        textStyle: base.copyWith(
                          color: cx.codeFg.withValues(alpha: 0.28),
                        ),
                        focusedTextStyle: base.copyWith(
                          color: cx.codeFg.withValues(alpha: 0.55),
                        ),
                      ),
                    ),
                  ),
                ),
        style: CodeEditorStyle(
          fontSize: base.fontSize,
          fontFamily: base.fontFamily,
          fontFamilyFallback: base.fontFamilyFallback,
          fontHeight: 1.65,
          textColor: cx.codeFg,
          backgroundColor: Colors.transparent,
          selectionColor: cx.accent.withValues(alpha: 0.28),
          cursorColor: cx.accent2,
          cursorLineColor: Colors.white.withValues(alpha: 0.035),
          codeTheme: CodeHighlightTheme(
            languages: {'yaml': CodeHighlightThemeMode(mode: langYaml)},
            theme: _highlightTheme,
          ),
        ),
      ),
    );
  }
}
