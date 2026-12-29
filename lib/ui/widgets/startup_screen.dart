import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';
import 'app_logo.dart';

class StartupScreen extends StatelessWidget {
  const StartupScreen({
    super.key,
    required this.loading,
    required this.onRetry,
  });

  final bool loading;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final dark = cx.isDark;
    final text1 = dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final text2 = dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final phone =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        MediaQuery.sizeOf(context).shortestSide < 600;
    return Semantics(
      container: true,
      liveRegion: true,
      label: loading ? '正在启动核心' : '核心未启动',
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: loading
                ? [
                    const _BareLogo(),
                    const SizedBox(height: 16),
                    Text(
                      'Clash-X',
                      style: context.text(
                        size: 19,
                        weight: FontWeight.w600,
                        color: text1,
                        letterSpacing: -0.38,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const _StartupSpinner(),
                        const SizedBox(width: 8),
                        Text(
                          '正在启动核心...',
                          style: context.text(
                            size: 13.5,
                            color: text2,
                            letterSpacing: -0.135,
                          ),
                        ),
                      ],
                    ),
                  ]
                : [
                    const _BareLogo(),
                    const SizedBox(height: 20),
                    Text(
                      '核心未启动',
                      textAlign: TextAlign.center,
                      style: context.text(
                        size: 14,
                        color: text2,
                        letterSpacing: -0.14,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _StartupRetryButton(phone: phone, onTap: onRetry),
                  ],
          ),
        ),
      ),
    );
  }
}

class _BareLogo extends StatelessWidget {
  const _BareLogo();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 60,
    child: Center(child: AppLogo(size: 52)),
  );
}

class _StartupSpinner extends StatefulWidget {
  const _StartupSpinner();

  @override
  State<_StartupSpinner> createState() => _StartupSpinnerState();
}

class _StartupSpinnerState extends State<_StartupSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  )..repeat();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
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
    final still = MediaQuery.disableAnimationsOf(context);
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: 20,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: _SpinnerPainter(
              angle: still ? 0 : _controller.value * math.pi * 2,
              track: cx.borderStrong,
              accent: cx.accent,
            ),
          ),
        ),
      ),
    );
  }
}

class _SpinnerPainter extends CustomPainter {
  const _SpinnerPainter({
    required this.angle,
    required this.track,
    required this.accent,
  });

  final double angle;
  final Color track;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.0;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = track,
    );
    canvas.drawArc(
      rect,
      -math.pi / 2 + angle,
      math.pi / 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = accent,
    );
  }

  @override
  bool shouldRepaint(_SpinnerPainter oldDelegate) =>
      oldDelegate.angle != angle ||
      oldDelegate.track != track ||
      oldDelegate.accent != accent;
}

class _StartupRetryButton extends StatefulWidget {
  const _StartupRetryButton({required this.phone, required this.onTap});

  final bool phone;
  final VoidCallback onTap;

  @override
  State<_StartupRetryButton> createState() => _StartupRetryButtonState();
}

class _StartupRetryButtonState extends State<_StartupRetryButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1,
          duration: const Duration(milliseconds: 100),
          child: AnimatedOpacity(
            opacity: _hover ? 0.9 : 1,
            duration: const Duration(milliseconds: 140),
            child: Container(
              height: widget.phone ? 40 : 36,
              padding: EdgeInsets.symmetric(horizontal: widget.phone ? 28 : 22),
              decoration: BoxDecoration(
                color: cx.accent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '重新启动',
                    style: context.text(
                      size: widget.phone ? 13.5 : 13,
                      weight: FontWeight.w500,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
