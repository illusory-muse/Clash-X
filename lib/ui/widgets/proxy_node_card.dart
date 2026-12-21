import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import 'common.dart';

class ProxyNodeCard extends StatelessWidget {
  const ProxyNodeCard({
    super.key,
    required this.node,
    required this.mobile,
    required this.selected,
    required this.testing,
    required this.canSelect,
    required this.onTap,
    this.onTest,
    this.unifiedDelay = false,
  });

  final ProxyEntry node;
  final bool mobile;
  final bool selected;
  final bool testing;
  final bool canSelect;
  final VoidCallback onTap;
  final VoidCallback? onTest;
  final bool unifiedDelay;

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
          style: context.text(
            size: mobile ? 13 : 12,
            height: mobile ? 1.5 : 16 / 12,
            weight: FontWeight.w600,
          ),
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
    final tested = delay != null;
    final latency = tested
        ? Text(
            delay <= 0 ? '超时' : '$delay ms',
            style: context.text(
              size: 12,
              height: 16 / 12,
              weight: FontWeight.w600,
              color: delay <= 0
                  ? cx.bad
                  : latencyColor(cx, delay, unifiedDelay: unifiedDelay),
              mono: true,
            ),
          )
        : null;
    final bars = tested
        ? SignalBars(delay: delay, unifiedDelay: unifiedDelay)
        : null;
    final spinner = SizedBox.square(
      dimension: 14,
      child: CircularProgressIndicator(
        strokeWidth: 1.75,
        color: cx.accent,
        backgroundColor: cx.borderStrong,
      ),
    );
    final testButton = _NodeTestButton(onTap: onTest, mobile: mobile);
    return Semantics(
      selected: selected,
      button: true,
      child: GlassCard(
        radius: 13,
        padding: mobile
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
            : const EdgeInsets.all(14),
        active: selected,
        onTap: onTap,
        child: mobile
            ? Row(
                children: [
                  Expanded(child: label),
                  const SizedBox(width: 12),
                  if (testing)
                    spinner
                  else if (!tested)
                    testButton
                  else
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [latency!, const SizedBox(width: 10), bars!],
                    ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  label,
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 18),
                    child: testing
                        ? Align(alignment: Alignment.centerLeft, child: spinner)
                        : !tested
                        ? Align(
                            alignment: Alignment.centerLeft,
                            child: testButton,
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Opacity(
                                opacity: canSelect ? 1 : 0.7,
                                child: bars!,
                              ),
                              latency!,
                            ],
                          ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _NodeTestButton extends StatefulWidget {
  const _NodeTestButton({required this.onTap, required this.mobile});

  final VoidCallback? onTap;
  final bool mobile;

  @override
  State<_NodeTestButton> createState() => _NodeTestButtonState();
}

class _NodeTestButtonState extends State<_NodeTestButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final enabled = widget.onTap != null;
    final button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (enabled) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox(
          width: widget.mobile ? 28 : 20,
          height: widget.mobile ? 28 : 18,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: _hover && enabled ? cx.accentSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                LucideIcons.zap,
                size: 14,
                color: enabled ? cx.accent : cx.text3,
              ),
            ),
          ),
        ),
      ),
    );
    return enabled ? Tooltip(message: '点击测速', child: button) : button;
  }
}
