import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../state/app_controller.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';
import '../control_view.dart' show AppScope;

import 'profile_cards.dart';
import 'profile_editor_view.dart';
import 'add_profile_modal.dart';
export 'add_profile_modal.dart' show showAddProfileModal;

class ProfilesView extends StatelessWidget {
  const ProfilesView({super.key, required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final editingId = c.editingProfileId;
    if (editingId != null && c.profiles.isNotEmpty) {
      final profile = c.profiles.firstWhere(
        (p) => p.id == editingId,
        orElse: () => c.profiles.first,
      );
      return ProfileEditorView(
        key: ValueKey('${profile.id}_${c.editingOverride}'),
        controller: c,
        profile: profile,
        isOverride: c.editingOverride,
        isMobile: isMobile,
      );
    }
    return isMobile ? _buildMobile(context, c) : _buildDesktop(context, c);
  }

  int _nodesFor(Profile p, AppController? c, bool active) {
    final raw = countProxyNodes(p.rawYaml);
    final live = active && c != null ? c.leafNodeCount : 0;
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '订阅与配置',
                      style: context.text(size: 14, weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '点击卡片切换生效配置，点右侧「更多」进行编辑',
                      style: context.text(size: 11, color: context.cx.text3),
                    ),
                  ],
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
                          onEditRaw: () => c.openEditor(p.id),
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
    if (c.profiles.isEmpty) {
      return Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Center(
                child: SizedBox(
                  width: double.infinity,
                  child: _ProfilesEmptyCard(isMobile: true, controller: c),
                ),
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: mobileFabBottom,
            child: _AddProfileFab(onTap: () => showAddProfileModal(context, c)),
          ),
        ],
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < c.profiles.length; i++) ...[
                  if (i > 0) const SizedBox(height: 12),
                  MobileProfileCard(
                    profile: c.profiles[i],
                    active: c.profiles[i].id == c.activeProfileId,
                    updating: c.updatingProfiles.contains(c.profiles[i].id),
                    nodes: _nodesFor(
                      c.profiles[i],
                      c,
                      c.profiles[i].id == c.activeProfileId,
                    ),
                    onSelect: () => c.selectProfile(c.profiles[i].id),
                    onEditRaw: () => c.openEditor(c.profiles[i].id),
                    onEditOverride: () =>
                        c.openEditor(c.profiles[i].id, override: true),
                    onUpdate: () => c.updateProfile(c.profiles[i].id),
                    onDelete: () => c.deleteProfile(c.profiles[i].id),
                  ),
                ],
              ],
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: mobileFabBottom,
          child: _AddProfileFab(onTap: () => showAddProfileModal(context, c)),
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

class _AddProfileFab extends StatefulWidget {
  const _AddProfileFab({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_AddProfileFab> createState() => _AddProfileFabState();
}

class _AddProfileFabState extends State<_AddProfileFab> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Tooltip(
      message: '添加配置',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTapDown: (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTapUp: (_) => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : (_hover ? 1.05 : 1.0),
            duration: const Duration(milliseconds: 150),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: cx.accent,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: cx.accent.withValues(alpha: 0.36),
                    blurRadius: 16,
                    spreadRadius: -4,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: const Icon(
                LucideIcons.plus,
                size: 20,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

