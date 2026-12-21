import 'package:flutter/material.dart';

import '../../theme/cx_theme.dart';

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
