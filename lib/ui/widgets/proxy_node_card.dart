import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import 'common.dart';

class ProxyNodeCard extends StatelessWidget {
  const ProxyNodeCard({
    super.key,
    required this.node,
    required this.selected,
    required this.testing,
    required this.onTap,
  });

  final ProxyEntry node;
  final bool selected;
  final bool testing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final delay = node.delay;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          node.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text(size: 13, height: 1.5, weight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        Text(
          protocolLabel(node.type),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text(size: 11, height: 1.5, color: cx.text3),
        ),
      ],
    );
    final latency = Text(
      testing
          ? '...'
          : switch (delay) {
              null => '—',
              0 => '超时',
              _ => '$delay ms',
            },
      style: context.text(
        size: 12,
        height: 16 / 12,
        weight: FontWeight.w600,
        color: testing
            ? cx.text2
            : delay == null
            ? cx.text3
            : latencyColor(cx, delay),
        mono: true,
      ),
    );
    final bars = SignalBars(delay: delay, testing: testing);
    return Semantics(
      selected: selected,
      button: true,
      child: GlassCard(
        radius: 13,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        active: selected,
        onTap: onTap,
        child: Row(
          children: [
            Expanded(child: label),
            const SizedBox(width: 12),
            latency,
            const SizedBox(width: 10),
            bars,
          ],
        ),
      ),
    );
  }
}
