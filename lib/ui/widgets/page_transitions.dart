import 'package:flutter/material.dart';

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
  late final AnimationController _controller;
  late final CurvedAnimation _curve;
  Widget? _overlay;
  Widget? get _currentOverlay => widget.overlay == null
      ? null
      : KeyedSubtree(key: ValueKey(widget.overlayKey), child: widget.overlay!);

  @override
  void initState() {
    super.initState();
    _overlay = _currentOverlay;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 230),
      value: _overlay == null ? 0 : 1,
    );
    _curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  @override
  void didUpdateWidget(covariant CxSlideOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.overlay != null) {
      final keyChanged =
          oldWidget.overlay == null ||
          oldWidget.overlayKey != widget.overlayKey;
      _overlay = _currentOverlay;
      if (keyChanged) {
        _controller.forward(from: 0);
      }
    } else if (oldWidget.overlay != null) {
      _controller.reverse().then((_) {
        if (mounted && widget.overlay == null) setState(() => _overlay = null);
      });
    }
  }

  @override
  void dispose() {
    _curve.dispose();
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
            child: overlay,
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
          setState(() => _previous = null);
        }
      });

  CxPageSwitcher? _previous;

  @override
  void didUpdateWidget(covariant CxPageSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pageKey != oldWidget.pageKey) {
      _previous = oldWidget;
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
    final previous = _previous;
    final direction = previous == null || widget.order >= previous.order
        ? 1.0
        : -1.0;
    // Direct Stack keys preserve a page's scroll and focus state across slots.
    Widget page(CxPageSwitcher value, {required bool outgoing}) =>
        IgnorePointer(
          key: ValueKey(value.pageKey),
          ignoring: previous != null,
          child: ExcludeFocus(
            excluding: outgoing,
            child: AnimatedBuilder(
              animation: _controller,
              child: RepaintBoundary(child: value.child),
              builder: (context, child) {
                final t = previous == null
                    ? 1.0
                    : Curves.easeOutCubic.transform(_controller.value);
                return FractionalTranslation(
                  translation: Offset(direction * (outgoing ? -t : 1 - t), 0),
                  child: child,
                );
              },
            ),
          ),
        );
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (previous != null) page(previous, outgoing: true),
          page(widget, outgoing: false),
        ],
      ),
    );
  }
}
