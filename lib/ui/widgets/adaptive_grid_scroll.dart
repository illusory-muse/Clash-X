import 'package:flutter/widgets.dart';

/// An equal-height grid remembers the first visible card, not a pixel offset.
/// [insets] includes any header before the first row and padding after the last.
class AdaptiveGridScroll extends StatefulWidget {
  const AdaptiveGridScroll({
    super.key,
    required this.columns,
    required this.rows,
    required this.gap,
    required this.insets,
    required this.builder,
  });

  final int columns;
  final int rows;
  final double gap;
  final EdgeInsets insets;
  final Widget Function(ScrollController controller) builder;

  @override
  State<AdaptiveGridScroll> createState() => _AdaptiveGridScrollState();
}

typedef _Anchor = ({int index, double dy, double stride, Key? key});

class _AdaptiveGridScrollState extends State<AdaptiveGridScroll> {
  late final ScrollController _controller;
  _Anchor? _anchor;

  @override
  void initState() {
    super.initState();
    final stored = PageStorage.maybeOf(context)?.readState(context);
    if (stored is _Anchor) {
      // Keep one entry per group; changing the filter invalidates the old one.
      _remember(stored.key == widget.key ? stored : null);
    }
    _controller = ScrollController(
      keepScrollOffset: false,
      initialScrollOffset: _offset,
    );
  }

  double get _offset {
    final a = _anchor;
    if (a == null) return 0;
    return ((a.index ~/ widget.columns) * a.stride + a.dy).clamp(
      0.0,
      double.infinity,
    );
  }

  void _remember(_Anchor? anchor) {
    _anchor = anchor;
    PageStorage.maybeOf(context)?.writeState(context, anchor);
  }

  @override
  void didUpdateWidget(AdaptiveGridScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_controller.hasClients ||
        widget.columns == oldWidget.columns ||
        widget.rows == 0) {
      return;
    }
    // Both callers are under LayoutBuilder: correct before the viewport lays
    // out the new rows, so it never paints the previous pixel offset.
    final position = _controller.position;
    if (position.isScrollingNotifier.value) _record(position, oldWidget);
    position.correctBy(_offset - position.pixels);
  }

  void _record(ScrollMetrics metrics, AdaptiveGridScroll grid) {
    if (metrics.pixels <= 0 || grid.rows == 0) {
      _remember(null);
      return;
    }
    // Include the missing last gap when measuring a row from the extent.
    final stride =
        (metrics.extentTotal - grid.insets.vertical + grid.gap) / grid.rows;
    if (!stride.isFinite || stride <= 0) {
      _remember(null);
      return;
    }
    // Anchor the first card whose center is still inside the viewport.
    final firstCenter = grid.insets.top + (stride - grid.gap) / 2;
    final row = ((metrics.pixels - firstCenter) / stride).ceil().clamp(
      0,
      grid.rows - 1,
    );
    _remember((
      index: row * grid.columns,
      dy: metrics.pixels - row * stride,
      stride: stride,
      key: grid.key,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollEndNotification>(
      onNotification: (event) {
        if (event.depth == 0) _record(event.metrics, widget);
        return false;
      },
      child: widget.builder(_controller),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
