import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

class SignalBars extends StatelessWidget {
  const SignalBars({
    super.key,
    required this.delay,
    this.testing = false,
    this.unifiedDelay = false,
  });

  final int? delay;
  final bool testing;
  final bool unifiedDelay;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final ms = testing ? null : delay;
    int level = 0;
    Color color = cx.text3;
    if (ms != null && ms > 0) {
      final medium = unifiedDelay ? 400 : 600;
      final strong = unifiedDelay ? 200 : 300;
      level = ms < strong ? 3 : (ms < medium ? 2 : 1);
      color = latencyColor(cx, ms, unifiedDelay: unifiedDelay);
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

/// Unified delay measures a reused connection; it reads lower than a full
/// handshake, so its warning threshold is lower.
Color latencyColor(CxColors cx, int ms, {bool unifiedDelay = false}) {
  if (ms <= 0) return cx.bad;
  return ms < (unifiedDelay ? 600 : 1000) ? cx.good : cx.warn;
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
