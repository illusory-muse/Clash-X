import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../utils/adaptive_columns.dart';
import '../../../theme/cx_theme.dart';
import '../../widgets/action_fab.dart';
import '../../widgets/adaptive_grid_scroll.dart';
import '../../widgets/common.dart';
import '../../app_scope.dart';

import 'add_profile_modal.dart';
import 'edit_profile_modal.dart';
import 'profile_cards.dart';

class ProfilesView extends StatelessWidget {
  const ProfilesView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    // The v1 library persists newest first, including existing installations.
    final ordered = c.profiles.reversed;
    return isMobile
        ? _buildMobile(context, c, ordered)
        : _buildWide(context, c, ordered);
  }

  Widget _card(BuildContext context, AppController c, Profile profile) {
    final id = profile.id;
    final active = id == c.activeProfileId;
    return ProfileCard(
      key: isMobile ? ValueKey(id) : null,
      mobile: isMobile,
      tablet: !isMobile && c.isAndroid,
      profile: profile,
      active: active,
      updating: c.updatingProfiles.contains(id),
      onSelect: c.webReadOnly ? null : () => c.selectProfile(id),
      onUpdate: c.canUpdateProfile(profile) ? () => c.updateProfile(id) : null,
      onEdit: () => showEditProfileModal(context, c, profile),
      onPreview: () => c.previewProfile(id),
      onDelete: c.webReadOnly ? null : () => c.deleteProfile(id),
    );
  }

  Widget _buildWide(
    BuildContext context,
    AppController c,
    Iterable<Profile> ordered,
  ) {
    const padding = EdgeInsets.fromLTRB(20, 20, 20, 24);
    const gap = 14.0;
    const headerHeight = 34.0;
    const headerGap = 16.0;
    // Borrow the extra hit area from the surrounding space so the grid and
    // its scroll anchor start at the same height on every wide layout.
    final touchPadding = c.isAndroid
        ? (kMinInteractiveDimension - headerHeight) / 2
        : 0.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - padding.horizontal;
        final cols = adaptiveColumnCount(
          width: width,
          minItemWidth: 230,
          gap: gap,
        );
        final itemWidth = (width - gap * (cols - 1)) / cols;
        return AdaptiveGridScroll(
          columns: cols,
          rows: (ordered.length + cols - 1) ~/ cols,
          gap: gap,
          insets: padding.copyWith(top: padding.top + headerHeight + headerGap),
          builder: (controller) => SingleChildScrollView(
            controller: controller,
            padding: padding.copyWith(top: padding.top - touchPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Text(
                        '配置',
                        style: context.text(size: 14, weight: FontWeight.w600),
                      ),
                    ),
                    SoftButton(
                      height: headerHeight,
                      touchPadding: touchPadding,
                      label: '更新',
                      icon: LucideIcons.refreshCw,
                      spinning: c.updatingProfiles.isNotEmpty,
                      onTap: c.webReadOnly ? null : c.updateAllProfiles,
                    ),
                    const SizedBox(width: 8),
                    PrimaryButton(
                      height: headerHeight,
                      touchPadding: touchPadding,
                      label: '添加',
                      icon: LucideIcons.plus,
                      onTap: () => showAddProfileModal(context, c),
                    ),
                  ],
                ),
                SizedBox(height: headerGap - touchPadding),
                if (c.profiles.isEmpty)
                  _ProfilesEmptyCard(isMobile: false, controller: c)
                else
                  Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final p in ordered)
                        SizedBox(
                          key: ValueKey(p.id),
                          width: itemWidth,
                          child: _card(context, c, p),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMobile(
    BuildContext context,
    AppController c,
    Iterable<Profile> ordered,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (c.profiles.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Center(
              child: SizedBox(
                width: double.infinity,
                child: _ProfilesEmptyCard(isMobile: true, controller: c),
              ),
            ),
          )
        else
          ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
            itemCount: c.profiles.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, index) =>
                _card(context, c, ordered.elementAt(index)),
          ),
        Positioned(
          right: 16,
          bottom: mobileFabBottom,
          child: ActionFab(
            icon: LucideIcons.plus,
            tooltip: '添加配置',
            onTap: () => showAddProfileModal(context, c),
          ),
        ),
      ],
    );
  }
}

class _ProfilesEmptyCard extends StatelessWidget {
  const _ProfilesEmptyCard({required this.isMobile, required this.controller});

  final bool isMobile;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    const buttonHeight = 36.0;
    final touchPadding = !isMobile && controller.isAndroid
        ? (kMinInteractiveDimension - buttonHeight) / 2
        : 0.0;
    final vertical = isMobile ? 48.0 : 56.0;
    return GlassCard(
      padding: EdgeInsets.fromLTRB(24, vertical, 24, vertical - touchPadding),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: cx.glassSubtle,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(LucideIcons.folderOpen, size: 24, color: cx.text3),
          ),
          const SizedBox(height: 12),
          Text(
            '还没有配置文件',
            style: context.text(size: 14, weight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            isMobile ? '导入订阅链接或本地文件即可开始使用' : '导入订阅链接或本地配置文件即可开始使用',
            textAlign: TextAlign.center,
            style: context.text(size: 12, color: cx.text3, height: 1.4),
          ),
          SizedBox(height: 14 - touchPadding),
          PrimaryButton(
            label: '添加配置',
            icon: LucideIcons.plus,
            height: buttonHeight,
            touchPadding: touchPadding,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onTap: () => showAddProfileModal(context, controller),
          ),
        ],
      ),
    );
  }
}
