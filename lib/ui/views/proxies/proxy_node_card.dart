import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';

class ProxyNodeCard extends StatelessWidget {
  const ProxyNodeCard({
    super.key,
    required this.node,
    required this.mobile,
    required this.selected,
    required this.testing,
    required this.onTap,
    this.switching = false,
    this.unifiedDelay = false,
  });

  final ProxyEntry node;
  final bool mobile;
  final bool selected;
  final bool switching;
  final bool testing;
  final VoidCallback? onTap;
  final bool unifiedDelay;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final delay = node.delay;
    final name = Text(
      node.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.text(
        size: mobile ? 13 : 12,
        height: mobile ? 1.5 : 16 / 12,
        weight: FontWeight.w600,
      ),
    );
    final protocol = Text(
      protocolLabel(node.type),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.text(size: 11, height: 1.5, color: cx.text3),
    );
    final Widget status;
    if (switching) {
      status = Semantics(
        liveRegion: true,
        child: Text(
          '切换中',
          style: context.text(size: 12, height: 1.4, color: cx.accent),
        ),
      );
    } else if (testing) {
      status = SizedBox.square(
        dimension: 14,
        child: CircularProgressIndicator(
          strokeWidth: 1.75,
          color: cx.accent,
          backgroundColor: cx.borderStrong,
        ),
      );
    } else if (delay == null) {
      status = Opacity(
        opacity: 0.45,
        child: Icon(LucideIcons.activity, size: 14, color: cx.text3),
      );
    } else {
      status = Text(
        delay <= 0 ? '超时' : '$delay ms',
        style: context.text(
          size: 12,
          height: 16 / 12,
          weight: FontWeight.w600,
          color: latencyColor(cx, delay, unifiedDelay: unifiedDelay),
          mono: true,
        ),
      );
    }
    return Semantics(
      selected: selected,
      enabled: onTap != null,
      button: true,
      child: GlassCard(
        radius: 13,
        padding: mobile
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
            : const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        active: selected,
        onTap: onTap,
        child: mobile
            ? Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [name, const SizedBox(height: 2), protocol],
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    height: 18,
                    child: Center(widthFactor: 1, child: status),
                  ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Tooltip(
                    message: node.name,
                    excludeFromSemantics: true,
                    child: name,
                  ),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 18),
                    child: Row(
                      children: [
                        Expanded(child: protocol),
                        const SizedBox(width: 8),
                        status,
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
