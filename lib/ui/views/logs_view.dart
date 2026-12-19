import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../widgets/common.dart';
import 'control_view.dart' show AppScope;

class LogsView extends StatefulWidget {
  const LogsView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  State<LogsView> createState() => _LogsViewState();
}

class _FollowingScrollController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _FollowingScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

class _FollowingScrollPosition extends ScrollPositionWithSingleContext {
  _FollowingScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  @override
  bool correctForNewDimensions(
    ScrollMetrics oldPosition,
    ScrollMetrics newPosition,
  ) {
    final wasAtBottom = oldPosition.maxScrollExtent - pixels <= 48;
    if (wasAtBottom && newPosition.maxScrollExtent != pixels) {
      correctPixels(newPosition.maxScrollExtent);
      return false;
    }
    return super.correctForNewDimensions(oldPosition, newPosition);
  }
}

class _LogsViewState extends State<LogsView> {
  final ScrollController _scroll = _FollowingScrollController();
  String? _lastFilter;
  bool _initialized = false;
  bool _revealed = false;

  List<LogEntry> _filtered(List<LogEntry> logs, String filter) {
    if (filter == 'all') return List<LogEntry>.from(logs);
    if (filter == 'WARN') {
      return logs.where((l) => l.level == 'WARN' || l.level == 'ERROR').toList();
    }
    return logs.where((l) => l.level == filter).toList();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final filtered = _filtered(c.logs, c.logFilter);
    if (!_initialized) {
      _initialized = true;
      _lastFilter = c.logFilter;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
        setState(() => _revealed = true);
      });
    } else if (_lastFilter != c.logFilter) {
      _lastFilter = c.logFilter;
      _revealed = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
        setState(() => _revealed = true);
      });
    } else {
    }
    return widget.isMobile
        ? _buildMobile(context, c, filtered)
        : _buildDesktop(context, c, filtered);
  }

  Widget _buildDesktop(BuildContext context, AppController c, List<LogEntry> filtered) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              PillTabs<String>(
                value: c.logFilter,
                onChanged: c.setLogFilter,
                items: const [
                  SegItem(value: 'all', label: '全部'),
                  SegItem(value: 'MATCH', label: '分流'),
                  SegItem(value: 'INFO', label: '信息'),
                  SegItem(value: 'WARN', label: '警告'),
                ],
              ),
              const Spacer(),
              SoftButton(
                label: c.logPaused ? '继续' : '暂停',
                icon: c.logPaused ? LucideIcons.play : LucideIcons.pause,
                active: c.logPaused,
                onTap: c.toggleLogPause,
              ),
              const SizedBox(width: 8),
              SoftButton(
                label: '清空',
                icon: LucideIcons.trash2,
                onTap: c.clearLogs,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: cx.codeBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: Opacity(
                opacity: _revealed ? 1 : 0,
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          '暂无日志输出',
                          style: context.text(
                            size: 12,
                            color: cx.codeFg.withValues(alpha: 0.5),
                            mono: true,
                          ),
                        ),
                      )
                    : Scrollbar(
                        controller: _scroll,
                        thumbVisibility: true,
                        child: _LogList(
                          key: ValueKey('desktop-logs-${c.logFilter}'),
                          controller: _scroll,
                          filtered: filtered,
                          builder: (entry, index) =>
                              _DesktopLogRow(entry: entry),
                          padding: const EdgeInsets.all(16),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobile(BuildContext context, AppController c, List<LogEntry> filtered) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              children: [
                for (final f in const [
                  ('all', '全部'),
                  ('MATCH', '分流'),
                  ('INFO', '信息'),
                  ('WARN', '警告'),
                ]) ...[
                  if (f.$1 != 'all') const SizedBox(width: 8),
                  CxChip(
                    label: f.$2,
                    selected: c.logFilter == f.$1,
                    accentStyle: true,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    onTap: () => c.setLogFilter(f.$1),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: GlassCard(
              padding: EdgeInsets.zero,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(15),
                child: Opacity(
                  opacity: _revealed ? 1 : 0,
                  child: filtered.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              '暂无日志输出',
                              style: context.text(size: 12, color: cx.text3),
                            ),
                          ),
                        )
                      : _LogList(
                          key: ValueKey('mobile-logs-${c.logFilter}'),
                          controller: _scroll,
                          filtered: filtered,
                          padding: EdgeInsets.zero,
                          rowBuilder: (entry, index, isFirst) => DecoratedBox(
                            decoration: BoxDecoration(
                              border: isFirst
                                  ? null
                                  : Border(
                                      top: BorderSide(
                                        color: cx.borderSoft,
                                        width: 1,
                                      ),
                                    ),
                            ),
                            child: _MobileLogRow(entry: entry),
                          ),
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LogList extends StatelessWidget {
  const _LogList({
    super.key,
    required this.controller,
    required this.filtered,
    this.padding = EdgeInsets.zero,
    this.builder,
    this.rowBuilder,
  });

  final ScrollController controller;
  final List<LogEntry> filtered;
  final EdgeInsetsGeometry padding;
  final Widget Function(LogEntry entry, int index)? builder;
  final Widget Function(LogEntry entry, int index, bool isFirst)? rowBuilder;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: controller,
      cacheExtent: 700,
      padding: padding,
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final entry = filtered[index];
        final row = rowBuilder != null
            ? rowBuilder!(entry, index, index == 0)
            : builder!(entry, index);
        return KeyedSubtree(key: ObjectKey(entry), child: row);
      },
    );
  }
}

class _DesktopLogRow extends StatelessWidget {
  const _DesktopLogRow({required this.entry});

  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 62,
            child: Text(
              entry.time,
              style: context.text(
                size: 11.5,
                mono: true,
                color: cx.codeFg.withValues(alpha: 0.45),
                height: 1.65,
              ),
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              entry.level,
              style: context.text(
                size: 11.5,
                mono: true,
                weight: FontWeight.w600,
                color: _logColor(cx, entry.level),
                height: 1.65,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              entry.message,
              style: context.text(
                size: 11.5,
                mono: true,
                color: cx.codeFg,
                height: 1.65,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileLogRow extends StatelessWidget {
  const _MobileLogRow({required this.entry});

  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final color = _logColor(cx, entry.level);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.only(top: 5),
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.message,
                  style: context.text(size: 11.5, height: 1.4, color: cx.text1),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        entry.level,
                        style: context.text(
                          size: 10,
                          weight: FontWeight.w600,
                          color: color,
                          mono: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      entry.time,
                      style: context.text(size: 10, color: cx.text3, mono: true),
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

Color _logColor(CxColors cx, String level) {
  switch (level) {
    case 'WARN':
      return cx.isDark ? const Color(0xFFFBBF24) : const Color(0xFFF59E0B);
    case 'ERROR':
      return cx.isDark ? const Color(0xFFF87171) : const Color(0xFFEF4444);
    case 'MATCH':
      return cx.isDark ? const Color(0xFF38BDF8) : const Color(0xFF0EA5E9);
    case 'INFO':
    default:
      return cx.isDark ? const Color(0xFF34D399) : const Color(0xFF10B981);
  }
}
