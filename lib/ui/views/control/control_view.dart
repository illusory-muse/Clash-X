import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart' show routingModes;
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../app_scope.dart';
import '../../widgets/common.dart';
import '../../widgets/speed_chart.dart';
import '../profiles/add_profile_modal.dart';

part 'power_button.dart';
part 'profile_strip.dart';
part 'routing_cards.dart';
part 'speed_panel.dart';
part 'status_cards.dart';

abstract class _TrafficPanel extends StatelessWidget {
  const _TrafficPanel();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return ListenableBuilder(
      listenable: c.traffic,
      builder: (context, _) => buildPanel(context, c),
    );
  }

  Widget buildPanel(BuildContext context, AppController c);
}

class ControlView extends StatelessWidget {
  const ControlView({
    super.key,
    required this.controller,
    required this.isMobile,
  });

  final AppController controller;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    if (isMobile) return LayoutBuilder(builder: _buildMobile);
    final c = AppScope.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          if (c.recoveryNotice case final notice?) _ErrorBanner(notice: notice),
          const _WideHero(),
          const _WideControls(),
          const _ProfileStrip(isMobile: false),
          const _BottomStrip(),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Mobile
  // ---------------------------------------------------------------------------

  Widget _buildMobile(BuildContext context, BoxConstraints bounds) {
    final c = controller;
    // Measure the body after safe areas, header and navigation. The original
    // 728dp breakpoint included a 24dp status bar, 44dp header and 84dp nav.
    final compact = bounds.maxHeight < 576;
    final gap = compact ? 10.0 : 12.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 4, 16, c.isAndroid ? 84 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.recoveryNotice case final notice?) ...[
                _ErrorBanner(notice: notice, compact: true),
                const SizedBox(height: 10),
              ],
              _MobileHeroChart(height: compact ? 104 : 108),
              SizedBox(height: gap),
              _CardRow(
                minHeight: compact ? 235 : 251,
                spacing: gap,
                children: [
                  Column(
                    spacing: gap,
                    children: [
                      const Expanded(child: _ModeCard(mobileBento: true)),
                      const _LanIpCard(mobile: true),
                    ],
                  ),
                  Column(
                    spacing: gap,
                    children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: compact ? 84 : 91,
                        ),
                        child: const _ExitIpCard(),
                      ),
                      const Expanded(child: _MobileTrafficCard()),
                    ],
                  ),
                ],
              ),
              SizedBox(height: gap),
              const _ProfileStrip(isMobile: true),
            ],
          ),
        ),
        if (c.isAndroid)
          Positioned(
            right: 16,
            bottom: mobileFabBottom,
            child: _VpnFab(controller: c),
          ),
      ],
    );
  }
}

class _CardRow extends StatelessWidget {
  const _CardRow({
    required this.minHeight,
    required this.children,
    this.spacing = 14,
    this.leading,
    this.trailing,
  }) : assert(leading == null || trailing == null);

  final double minHeight;
  final List<Widget> children;
  final double spacing;
  final Widget? leading;
  final Widget? trailing;

  Widget _row(List<Widget> cards) => ConstrainedBox(
    constraints: BoxConstraints(minHeight: minHeight),
    child: IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: spacing,
        children: [for (final card in cards) Expanded(child: card)],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      if (leading == null && trailing == null) return _row(children);
      final cards = [?leading, ...children, ?trailing];
      final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
      if (bounds.maxWidth >= 620 * math.max(1.0, scale)) return _row(cards);
      if (bounds.maxWidth < 400) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: spacing,
          children: [
            for (final card in cards)
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: card,
              ),
          ],
        );
      }
      // Keep the paired cards together when the third needs its own line.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: spacing,
        children: [?leading, _row(children), ?trailing],
      );
    },
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.notice, this.compact = false});

  final RecoveryNotice notice;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      padding: EdgeInsets.all(compact ? 12 : 14),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: cx.bad.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(LucideIcons.triangleAlert, size: 16, color: cx.bad),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  notice.title,
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  notice.message,
                  maxLines: compact ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(size: 11, color: cx.text3, height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SoftButton(
            label: notice.action,
            icon: LucideIcons.refreshCw,
            touchPadding: !compact && AppScope.of(context).isAndroid ? 7 : 0,
            onTap: notice.retry,
          ),
        ],
      ),
    );
  }
}
