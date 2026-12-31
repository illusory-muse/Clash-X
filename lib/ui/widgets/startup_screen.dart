import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import 'app_logo.dart';
import 'buttons.dart';

enum StartupScreenStatus { loading, configError, failure }

class StartupScreen extends StatelessWidget {
  const StartupScreen({
    super.key,
    this.status = StartupScreenStatus.loading,
    this.description,
    this.onAction,
  });

  factory StartupScreen.forController(AppController controller) {
    if (controller.canCancelConfig) {
      return StartupScreen(
        status: StartupScreenStatus.configError,
        onAction: () => unawaited(controller.cancelConfig()),
      );
    }
    if (controller.canRetryStartup) {
      return StartupScreen(
        status: StartupScreenStatus.failure,
        description: controller.startupErrorDescription,
        onAction: () => unawaited(controller.retryStartup()),
      );
    }
    return const StartupScreen();
  }

  final StartupScreenStatus status;
  final String? description;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final dark = context.cx.isDark;
    final text1 = dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final text2 = dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    const padding = EdgeInsets.fromLTRB(24, 24, 24, 44);
    final (label, Widget body) = switch (status) {
      StartupScreenStatus.loading => (
        '等待核心启动',
        Padding(
          padding: padding,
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
              const SizedBox(height: 12),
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
            ],
          ),
        ),
      ),
      StartupScreenStatus.configError => (
        '当前配置无法启动',
        SingleChildScrollView(
          primary: false,
          padding: padding,
          child: _ErrorBody(
            title: '当前配置无法启动',
            actionLabel: '取消当前配置',
            onAction: onAction,
          ),
        ),
      ),
      StartupScreenStatus.failure => (
        '核心启动失败',
        SingleChildScrollView(
          primary: false,
          padding: padding,
          child: _ErrorBody(
            title: '核心启动失败',
            description: description,
            actionLabel: '重试',
            onAction: onAction,
          ),
        ),
      ),
    };
    return Semantics(
      container: true,
      liveRegion: true,
      label: label,
      child: Center(child: body),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({
    required this.title,
    required this.actionLabel,
    this.description,
    this.onAction,
  });

  final String title;
  final String actionLabel;
  final String? description;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final dark = context.cx.isDark;
    final text1 = dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final text2 = dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final phone = context.isPhoneLayout;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _BareLogo(),
        const SizedBox(height: 16),
        Text(
          title,
          textAlign: TextAlign.center,
          style: context.text(
            size: 17,
            weight: FontWeight.w600,
            color: text1,
            letterSpacing: -0.255,
          ),
        ),
        if (description case final text?) ...[
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: context.text(size: 13, color: text2, height: 1.55),
            ),
          ),
        ],
        if (onAction case final action?) ...[
          const SizedBox(height: 20),
          PrimaryButton(
            key: const ValueKey('startup-action'),
            label: actionLabel,
            onTap: action,
            height: phone ? 42 : 36,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            radius: 999,
            minWidth: phone ? 168 : 120,
            fontSize: phone ? 13.5 : 13,
            textWeight: FontWeight.w500,
            hoverOpacity: 0.9,
            shadow: false,
          ),
        ],
      ],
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
        dimension: 18,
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
