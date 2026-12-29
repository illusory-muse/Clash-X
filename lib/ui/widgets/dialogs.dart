import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import 'navigation.dart';

Widget glassDialogBackdrop(CxColors cx) => GlassBlur(
  blur: 8,
  color: cx.isDark
      ? const Color.fromRGBO(0, 0, 0, 0.52)
      : const Color.fromRGBO(15, 23, 42, 0.40),
);

BoxDecoration glassDialogDecoration(CxColors cx) => BoxDecoration(
  color: cx.isDark ? const Color(0xFF1D212B) : Colors.white,
  borderRadius: BorderRadius.circular(16),
  border: Border.all(color: cx.borderSoft),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: cx.isDark ? 0.6 : 0.24),
      blurRadius: 44,
      spreadRadius: -8,
      offset: const Offset(0, 18),
    ),
  ],
);

Future<T?> showGlassDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required AppController controller,
  bool barrierDismissible = true,
  bool avoidKeyboard = false,
  double maxWidth = 420,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = RawDialogRoute<T>(
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierDismissible
        ? MaterialLocalizations.of(context).modalBarrierDismissLabel
        : null,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      final cx = dialogContext.cx;
      final curved = animation.drive(CurveTween(curve: Curves.easeOutCubic));
      return Stack(
        children: [
          Positioned.fill(
            child: FadeTransition(
              opacity: curved,
              child: IgnorePointer(child: glassDialogBackdrop(cx)),
            ),
          ),
          Center(
            child: _DialogPadding(
              avoidKeyboard: avoidKeyboard,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: FadeTransition(
                  opacity: curved,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
                    child: Material(
                      color: Colors.transparent,
                      child: Container(
                        decoration: glassDialogDecoration(cx),
                        child: controller.isWeb
                            ? ListenableBuilder(
                                listenable: controller,
                                builder: (context, _) => builder(context),
                              )
                            : builder(dialogContext),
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
  if (!controller.isWeb) return navigator.push(route);
  if (!controller.supportsProfiles) return null;
  void onSessionChanged() {
    if (!controller.supportsProfiles && route.isActive) {
      navigator.removeRoute(route);
    }
  }

  controller.addListener(onSessionChanged);
  try {
    return await navigator.push(route);
  } finally {
    controller.removeListener(onSessionChanged);
  }
}

class _DialogPadding extends StatelessWidget {
  const _DialogPadding({required this.avoidKeyboard, required this.child});

  final bool avoidKeyboard;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const margin = EdgeInsets.all(16);
    if (!avoidKeyboard) return Padding(padding: margin, child: child);
    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      padding: margin + MediaQuery.viewInsetsOf(context),
      child: child,
    );
  }
}

class ToastHost extends StatefulWidget {
  const ToastHost({
    super.key,
    required this.controller,
    required this.child,
    this.enabled = true,
  });

  final AppController controller;
  final Widget child;
  final bool enabled;

  @override
  State<ToastHost> createState() => _ToastHostState();
}

class _ToastHostState extends State<ToastHost> {
  String _message = '';
  bool _visible = false;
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

  @override
  void didUpdateWidget(ToastHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _timer?.cancel();
      _message = '';
      _visible = false;
    }
  }

  void _hide() {
    _timer?.cancel();
    if (_visible || _message.isNotEmpty) {
      setState(() {
        _message = '';
        _visible = false;
      });
    }
  }

  void _onToast() {
    final data = widget.controller.toastNotifier.value;
    if (data == null) {
      _hide();
      return;
    }
    if (data.id == _lastId) return;
    _lastId = data.id;
    if (!widget.enabled) return;
    _timer?.cancel();
    setState(() {
      _message = data.message;
      _visible = true;
    });
    _timer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = widget.controller;
    final mobile = usesBottomNavigation(context, c);
    final bottom =
        MediaQuery.viewPaddingOf(context).bottom +
        (mobile ? mobileNavigationSpace : 14);
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          left: 16,
          right: 16,
          bottom:
              math.max(bottom, MediaQuery.viewInsetsOf(context).bottom) + 12,
          child: IgnorePointer(
            child: Center(
              child: AnimatedSlide(
                offset: _visible ? Offset.zero : const Offset(0, 0.6),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: _visible ? 1 : 0,
                  onEnd: () {
                    if (!_visible) setState(() => _message = '');
                  },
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
                      _message,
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
