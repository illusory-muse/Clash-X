import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';
import 'app_logo.dart';
import 'buttons.dart';

class StartupScreen extends StatelessWidget {
  const StartupScreen({super.key, this.onResetConfig});

  final VoidCallback? onResetConfig;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final dark = cx.isDark;
    final text1 = dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final text2 = dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return Semantics(
      container: true,
      liveRegion: true,
      label: '等待核心启动',
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                    '等待核心启动...',
                    style: context.text(
                      size: 13.5,
                      color: text2,
                      letterSpacing: -0.135,
                    ),
                  ),
                ],
              ),
              if (onResetConfig != null) ...[
                const SizedBox(height: 20),
                SoftButton(
                  key: const ValueKey('startup-reset-config'),
                  label: '重置配置',
                  onTap: onResetConfig,
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
              ],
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
