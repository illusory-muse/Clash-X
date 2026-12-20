import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class SignalBars extends StatelessWidget {
  const SignalBars({super.key, required this.delay, this.testing = false});

  final int? delay;
  final bool testing;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final ms = testing ? null : delay;
    int level = 0;
    Color color = cx.text3;
    if (ms != null && ms > 0) {
      level = ms < 100 ? 3 : (ms < 250 ? 2 : 1);
      color = latencyColor(cx, ms);
    } else if (ms == 0) {
      color = cx.bad;
    }
    return SizedBox(
      height: 12,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Container(
              width: 3,
              height: const [5.0, 8.0, 11.0][i],
              decoration: BoxDecoration(
                color: i < level ? color : cx.borderStrong,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Color latencyColor(CxColors cx, int ms) {
  if (ms <= 0) return cx.bad;
  if (ms < 140) return cx.good;
  if (ms < 320) return cx.warn;
  return cx.bad;
}

class StatusOrb extends StatelessWidget {
  const StatusOrb({super.key, required this.on, this.size = 8});

  final bool on;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    if (!on) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: cx.text3.withValues(alpha: 0.55),
          shape: BoxShape.circle,
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: cx.good,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: cx.good.withValues(alpha: 0.45),
            blurRadius: 10,
            spreadRadius: 2,
          ),
        ],
      ),
    );
  }
}
