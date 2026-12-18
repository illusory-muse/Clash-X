import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class SpeedChart extends StatelessWidget {
  const SpeedChart({
    super.key,
    required this.downHistory,
    required this.upHistory,
  });

  final List<int> downHistory;
  final List<int> upHistory;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return RepaintBoundary(
      child: CustomPaint(
        painter: _SpeedChartPainter(
          downHistory: downHistory,
          upHistory: upHistory,
          downColor: cx.chartDown,
          upColor: cx.chartUp,
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _SpeedChartPainter extends CustomPainter {
  _SpeedChartPainter({
    required this.downHistory,
    required this.upHistory,
    required this.downColor,
    required this.upColor,
  });

  final List<int> downHistory;
  final List<int> upHistory;
  final Color downColor;
  final Color upColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final down = downHistory.isEmpty ? <int>[0, 0] : downHistory;
    final up = upHistory.isEmpty ? <int>[0, 0] : upHistory;
    var maxVal = math.max(96 * 1024, 0);
    for (final v in down) {
      if (v > maxVal) maxVal = v;
    }
    for (final v in up) {
      if (v > maxVal) maxVal = v;
    }
    maxVal = (maxVal * 1.2).ceil();

    void wave(List<int> data, Color color, double fillAlpha, double strokeWidth) {
      if (data.length < 2) return;
      final stepX = w / (data.length - 1);
      final pts = <Offset>[];
      for (var i = 0; i < data.length; i++) {
        final v = math.min(data[i], maxVal).toDouble();
        final y = 4 + (h - 8) * (1 - v / maxVal);
        pts.add(Offset(i * stepX, y));
      }

      final fillPath = Path()..moveTo(pts.first.dx, h);
      fillPath.lineTo(pts.first.dx, pts.first.dy);
      for (var i = 0; i < pts.length - 1; i++) {
        final midX = (pts[i].dx + pts[i + 1].dx) / 2;
        final midY = (pts[i].dy + pts[i + 1].dy) / 2;
        fillPath.quadraticBezierTo(pts[i].dx, pts[i].dy, midX, midY);
      }
      fillPath.lineTo(pts.last.dx, pts.last.dy);
      fillPath.lineTo(pts.last.dx, h);
      fillPath.close();

      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: fillAlpha),
            color.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h))
        ..style = PaintingStyle.fill;
      canvas.drawPath(fillPath, fillPaint);

      final strokePath = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 0; i < pts.length - 1; i++) {
        final midX = (pts[i].dx + pts[i + 1].dx) / 2;
        final midY = (pts[i].dy + pts[i + 1].dy) / 2;
        strokePath.quadraticBezierTo(pts[i].dx, pts[i].dy, midX, midY);
      }
      strokePath.lineTo(pts.last.dx, pts.last.dy);
      final strokePaint = Paint()
        ..color = color.withValues(alpha: 0.95)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(strokePath, strokePaint);
    }

    wave(up, upColor, 0.08, 1.5);
    wave(down, downColor, 0.22, 2.3);
  }

  @override
  bool shouldRepaint(covariant _SpeedChartPainter oldDelegate) {
    return oldDelegate.downHistory != downHistory ||
        oldDelegate.upHistory != upHistory ||
        oldDelegate.downColor != downColor ||
        oldDelegate.upColor != upColor;
  }
}

/// A tiny animated helper for numeric values that change over time.
class AnimatedSpeedText extends StatelessWidget {
  const AnimatedSpeedText({
    super.key,
    required this.value,
    required this.style,
    this.duration = const Duration(milliseconds: 300),
  });

  final String value;
  final TextStyle style;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: duration,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.centerRight,
        children: [...previousChildren, if (currentChild != null) currentChild],
      ),
      child: Text(value, key: ValueKey(value), style: style),
    );
  }
}

/// Utility used by the control view to schedule a delayed refresh.
Future<void> delayed(Duration duration, void Function() action) =>
    Future<void>.delayed(duration, action);
