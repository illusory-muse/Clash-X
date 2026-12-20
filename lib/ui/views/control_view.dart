import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../app_scope.dart';
import '../widgets/common.dart';
import '../widgets/speed_chart.dart';
import 'profiles_view.dart' show showAddProfileModal;

part 'control/power_button.dart';
part 'control/profile_strip.dart';
part 'control/routing_cards.dart';
part 'control/speed_panel.dart';
part 'control/status_cards.dart';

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
    return isMobile ? _buildMobile(context) : _buildDesktop(context);
  }

  // ---------------------------------------------------------------------------
  // Desktop / Web
  // ---------------------------------------------------------------------------

  Widget _buildDesktop(BuildContext context) {
    final c = controller;
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 86),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!c.running && c.coreError != null && !c.connecting) ...[
                  _ErrorBanner(controller: c),
                  const SizedBox(height: 14),
                ],
                const _DesktopHero(),
                const SizedBox(height: 14),
                const _DesktopControls(),
                const SizedBox(height: 14),
                const _ProfileStrip(isMobile: false),
                const SizedBox(height: 14),
                const _BottomStrip(),
              ],
            ),
          ),
        ),
        if (!c.isWeb)
          Positioned(
            right: 20,
            bottom: 20,
            child: _PowerFab(controller: c, size: 44),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Mobile
  // ---------------------------------------------------------------------------

  Widget _buildMobile(BuildContext context) {
    final c = controller;
    // Short three-button/nav layouts have less usable height than the 760dp
    // design canvas; tighten vertical chrome while keeping fonts readable.
    final availableHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).bottom;
    final compact = availableHeight < 728;
    final gap = compact ? 10.0 : 12.0;
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!c.running && c.coreError != null && !c.connecting) ...[
                  _ErrorBanner(controller: c, compact: true),
                  const SizedBox(height: 10),
                ],
                _MobileHeroChart(height: compact ? 104 : 108),
                SizedBox(height: gap),
                _CardRow(
                  minHeight: compact ? 235 : 251,
                  spacing: gap,
                  stackWhenNarrow: false,
                  children: [
                    Column(
                      spacing: gap,
                      children: [
                        const Expanded(child: _ModeCard(mobileBento: true)),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: compact ? 84 : 91,
                          ),
                          child: const _LanIpCard(mobile: true),
                        ),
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
        ),
        Positioned(
          right: 16,
          bottom: mobileFabBottom,
          child: _PowerFab(controller: c, size: 48),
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
    this.stackWhenNarrow = true,
  });

  final double minHeight;
  final List<Widget> children;
  final double spacing;
  final bool stackWhenNarrow;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      if (stackWhenNarrow && bounds.maxWidth < 620) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: spacing,
          children: [
            for (final card in children)
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: card,
              ),
          ],
        );
      }
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: spacing,
            children: [for (final card in children) Expanded(child: card)],
          ),
        ),
      );
    },
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.controller, this.compact = false});

  final AppController controller;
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
                  '内核未运行',
                  style: context.text(size: 12, weight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  controller.coreError ?? '',
                  maxLines: compact ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(size: 11, color: cx.text3, height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SoftButton(
            label: '重试',
            icon: LucideIcons.refreshCw,
            onTap: controller.connecting ? null : controller.reconnect,
          ),
        ],
      ),
    );
  }
}
