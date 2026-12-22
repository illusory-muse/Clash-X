import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        SelectedContent,
        SelectionEvent,
        SelectionResult,
        SelectAllSelectionEvent;

import '../../models/models.dart';
import '../../theme/cx_theme.dart';
import '../widgets/common.dart';
import '../widgets/feed_toolbar.dart';
import '../app_scope.dart';

class LogsView extends StatelessWidget {
  static const _mobilePadding = EdgeInsets.fromLTRB(16, 4, 16, 8);

  const LogsView({super.key, required this.isMobile, this.onCloseMobileSearch});

  final bool isMobile;
  final VoidCallback? onCloseMobileSearch;

  static const _filters = [
    SegItem(value: 'all', label: '全部'),
    SegItem(value: 'INFO', label: '信息'),
    SegItem(value: 'WARN', label: '警告'),
    SegItem(value: 'ERROR', label: '错误'),
  ];

  @override
  Widget build(BuildContext context) {
    final c = AppScope.read(context);
    final cx = context.cx;
    final logs = c.logs;
    final body = ListenableBuilder(
      listenable: logs,
      builder: (context, _) {
        final entries = logs.visible;
        return entries.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    logs.query.isEmpty
                        ? '暂无日志输出'
                        : '未找到匹配「${logs.search.trim()}」的日志',
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(
                      mono: !isMobile,
                      color: isMobile
                          ? cx.text3
                          : cx.codeFg.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              )
            : _LogList(
                key: ValueKey((logs.filter, logs.query)),
                entries: entries,
                mobile: isMobile,
              );
      },
    );
    return Padding(
      padding: isMobile ? _mobilePadding : const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: isMobile ? 12 : 14,
        children: [
          ListenableBuilder(
            listenable: logs.criteria,
            builder: (context, _) => FeedToolbar(
              isMobile: isMobile,
              filters: _filters,
              filter: logs.filter,
              onFilter: logs.setFilter,
              search: logs.search,
              hint: isMobile ? '搜索日志关键字或域名' : '搜索日志',
              onSearch: c.searchInput(logs.setSearch, mobile: isMobile),
              onClear: logs.clear,
              onCloseMobileSearch: onCloseMobileSearch,
            ),
          ),
          Expanded(
            child: isMobile
                ? GlassCard.list(child: body)
                : Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: cx.codeBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                    child: body,
                  ),
          ),
        ],
      ),
    );
  }
}

class _LogList extends StatefulWidget {
  const _LogList({super.key, required this.entries, required this.mobile});

  final List<LogEntry> entries;
  final bool mobile;

  @override
  State<_LogList> createState() => _LogListState();
}

class _LogListState extends State<_LogList> {
  final _scroll = ScrollController(keepScrollOffset: false);
  static const _followDistance = 48.0;
  LogEntry? _readingFrom;
  late Map<LogEntry, int> _indices = _indexEntries();

  Map<LogEntry, int> _indexEntries() {
    final indices = Map<LogEntry, int>.identity();
    final entries = widget.entries;
    for (var i = 0; i < entries.length; i++) {
      indices[entries[i]] = i;
    }
    return indices;
  }

  late final _selection = _LogSelection(() => widget.entries);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_trackReadingPosition);
  }

  void _trackReadingPosition() {
    if (_scroll.offset > _followDistance) {
      _readingFrom ??= widget.entries.last;
    } else if (_readingFrom != null) {
      setState(() => _readingFrom = null);
    }
  }

  @override
  void didUpdateWidget(_LogList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.entries, widget.entries)) return;
    _indices = _indexEntries();
    if (!_scroll.hasClients) {
      _readingFrom = null;
      return;
    }
    if (_scroll.offset <= _followDistance) {
      _readingFrom = null;
      // jumpTo cancels any drag in progress, even a slow one just starting.
      if (_scroll.offset > 0 && !_scroll.position.isScrollingNotifier.value) {
        _scroll.jumpTo(0);
      }
    } else if (_readingFrom == null || !_indices.containsKey(_readingFrom)) {
      _readingFrom = widget.entries.last;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    late final indices = _indices;
    final last = _readingFrom == null
        ? entries.length - 1
        : indices[_readingFrom]!;
    final mobile = widget.mobile;
    // Index zero is already at the live end. Loose, bounded height keeps a
    // short feed at the top without laying out the entire history on entry.
    final list = NotificationListener<ScrollMetricsNotification>(
      onNotification: (event) {
        if (_readingFrom != null && event.metrics.pixels <= _followDistance) {
          setState(() => _readingFrom = null);
        }
        return false;
      },
      child: Align(
        alignment: Alignment.topCenter,
        child: ListView.builder(
          controller: _scroll,
          reverse: true,
          shrinkWrap: true,
          padding: mobile
              ? EdgeInsets.only(
                  bottom: mobileKeyboardInset(
                    context,
                    pageMargin: LogsView._mobilePadding.bottom,
                  ),
                )
              : const EdgeInsets.all(16),
          cacheExtent: 120,
          itemCount: last + 1,
          findChildIndexCallback: (key) {
            final index = indices[(key as ObjectKey).value];
            return index == null || index > last ? null : last - index;
          },
          itemBuilder: (context, index) {
            final entry = entries[last - index];
            return KeyedSubtree(
              key: ObjectKey(entry),
              child: mobile
                  ? _MobileLogRow(entry: entry, first: index == last)
                  : _DesktopLogRow(entry: entry),
            );
          },
        ),
      ),
    );
    if (mobile) return list;
    return Scrollbar(
      controller: _scroll,
      thumbVisibility: true,
      child: SelectionArea(
        child: SelectionContainer(delegate: _selection, child: list),
      ),
    );
  }
}

// Lazy rows outside the viewport have no Selectable. Select All must still
// copy the complete filtered snapshot, not just the currently mounted rows.
class _LogSelection extends StaticSelectionContainerDelegate {
  _LogSelection(this.entries);
  final List<LogEntry> Function() entries;
  SelectedContent? _all;

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    _all = event is SelectAllSelectionEvent
        ? SelectedContent(
            plainText: entries()
                .map((e) => '${e.time} ${e.level} ${e.message}')
                .join('\n'),
          )
        : null;
    return super.dispatchSelectionEvent(event);
  }

  @override
  SelectedContent? getSelectedContent() {
    if (_all != null) return _all;
    // Scrollable concatenates its mounted rows. Drop only the final synthetic
    // separator, not whitespace or line breaks in the selected message itself.
    final text = super.getSelectedContent()?.plainText;
    if (text == null) return null;
    return SelectedContent(
      plainText: text.endsWith('\n')
          ? text.substring(0, text.length - 1)
          : text,
    );
  }
}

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

class _DesktopLogRow extends StatefulWidget {
  const _DesktopLogRow({required this.entry});
  final LogEntry entry;

  @override
  State<_DesktopLogRow> createState() => _DesktopLogRowState();
}

class _DesktopLogRowState extends State<_DesktopLogRow> {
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

class _MobileLogRow extends StatelessWidget {
  const _MobileLogRow({required this.entry, required this.first});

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
