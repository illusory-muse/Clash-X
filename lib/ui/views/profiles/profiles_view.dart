import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/action_fab.dart';
import '../../widgets/common.dart';
import '../control_view.dart' show AppScope;

import 'add_profile_modal.dart';
import 'edit_profile_modal.dart';
import 'profile_cards.dart';

class ProfilesView extends StatelessWidget {
  const ProfilesView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return isMobile ? _buildMobile(context, c) : _buildDesktop(context, c);
  }

  int _nodesFor(Profile p, AppController c, bool active) {
    final raw = countProxyNodes(p.rawYaml);
    final live = active ? c.leafNodeCount : 0;
    return math.max(raw, live);
  }

  Widget _buildDesktop(BuildContext context, AppController c) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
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
                label: '全部更新',
                icon: LucideIcons.refreshCw,
                onTap: c.updateAllProfiles,
              ),
              const SizedBox(width: 8),
              PrimaryButton(
                label: '添加订阅',
                icon: LucideIcons.plus,
                onTap: () => showAddProfileModal(context, c),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (c.profiles.isEmpty)
            _ProfilesEmptyCard(isMobile: false, controller: c)
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final cols = width >= 560 ? 2 : 1;
                const gap = 14.0;
                final itemWidth = (width - gap * (cols - 1)) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final p in c.profiles)
                      SizedBox(
                        width: itemWidth,
                        child: DesktopProfileCard(
                          profile: p,
                          active: p.id == c.activeProfileId,
                          updating: c.updatingProfiles.contains(p.id),
                          nodes: _nodesFor(p, c, p.id == c.activeProfileId),
                          onSelect: () => c.selectProfile(p.id),
                          onUpdate: () => c.updateProfile(p.id),
                          onEdit: () => showEditProfileModal(context, c, p),
                          onEditOverride: () =>
                              c.openEditor(p.id, override: true),
                          onDelete: () => c.deleteProfile(p.id),
                        ),
                      ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildMobile(BuildContext context, AppController c) {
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
            itemBuilder: (context, index) {
              final profile = c.profiles[index];
              final id = profile.id;
              final active = id == c.activeProfileId;
              return MobileProfileCard(
                key: ValueKey(id),
                profile: profile,
                active: active,
                updating: c.updatingProfiles.contains(id),
                nodes: _nodesFor(profile, c, active),
                onSelect: () => c.selectProfile(id),
                onEdit: () => showEditProfileModal(context, c, profile),
                onEditOverride: () => c.openEditor(id, override: true),
                onUpdate: () => c.updateProfile(id),
                onDelete: () => c.deleteProfile(id),
              );
            },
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
    return GlassCard(
      padding: EdgeInsets.symmetric(
        horizontal: 24,
        vertical: isMobile ? 48 : 56,
      ),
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
          const SizedBox(height: 14),
          PrimaryButton(
            label: '添加配置',
            icon: LucideIcons.plus,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onTap: () => showAddProfileModal(context, controller),
          ),
        ],
      ),
    );
  }
}
