import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/models.dart';
import '../../services/platform_adapter.dart';
import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import 'control_view.dart' show AppScope;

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
                        child: _DesktopProfileCard(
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
                  _MobileProfileCard(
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

class _DesktopProfileCard extends StatelessWidget {
  const _DesktopProfileCard({
    required this.profile,
    required this.active,
    required this.updating,
    required this.nodes,
    required this.onSelect,
    required this.onUpdate,
    required this.onEditRaw,
    required this.onEditOverride,
    required this.onDelete,
  });

  final Profile profile;
  final bool active;
  final bool updating;
  final int nodes;
  final VoidCallback onSelect;
  final VoidCallback onUpdate;
  final VoidCallback onEditRaw;
  final VoidCallback onEditOverride;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      radius: 13,
      padding: const EdgeInsets.all(16),
      active: active,
      hoverable: true,
      onTap: onSelect,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(size: 14, weight: FontWeight.w600),
                      ),
                    ),
                    if (active) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cx.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '使用中',
                          style: context.text(
                            size: 10,
                            weight: FontWeight.w500,
                            color: cx.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SoftIconButton(
                icon: LucideIcons.refreshCw,
                size: 28,
                iconSize: 14,
                bg: cx.glassSubtle,
                tooltip: '更新订阅',
                onTap: updating ? null : onUpdate,
              ),
              const SizedBox(width: 4),
              _ProfileMenuButton(
                onEditRaw: onEditRaw,
                onEditOverride: onEditOverride,
                onDelete: onDelete,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                '$nodes 个节点',
                style: context.text(size: 11, color: cx.text3),
              ),
              const Spacer(),
              Text(
                '更新于 ${formatRelativeTime(profile.updatedAt)}',
                style: context.text(size: 11, color: cx.text3),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProfileMenuButton extends StatefulWidget {
  const _ProfileMenuButton({
    required this.onEditRaw,
    required this.onEditOverride,
    required this.onDelete,
  });

  final VoidCallback onEditRaw;
  final VoidCallback onEditOverride;
  final VoidCallback onDelete;

  @override
  State<_ProfileMenuButton> createState() => _ProfileMenuButtonState();
}

class _ProfileMenuButtonState extends State<_ProfileMenuButton> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();

  void _toggle() {
    if (_portal.isShowing) {
      _portal.hide();
    } else {
      _portal.show();
    }
    setState(() {});
  }

  void _hide() {
    if (_portal.isShowing) {
      _portal.hide();
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final overlay = Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _hide,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomRight,
          followerAnchor: Alignment.topRight,
          offset: const Offset(0, 6),
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 164,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: cx.isDark ? const Color(0xFF242834) : Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cx.borderSoft),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: cx.isDark ? 0.55 : 0.16,
                    ),
                    blurRadius: 28,
                    spreadRadius: -6,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _MenuRow(
                    icon: LucideIcons.fileCode2,
                    label: '编辑配置',
                    onTap: () {
                      _hide();
                      widget.onEditRaw();
                    },
                  ),
                  _MenuRow(
                    icon: LucideIcons.layers,
                    label: '覆写配置',
                    onTap: () {
                      _hide();
                      widget.onEditOverride();
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Divider(height: 1, color: cx.borderSoft),
                  ),
                  _MenuRow(
                    icon: LucideIcons.trash2,
                    label: '删除配置',
                    danger: true,
                    onTap: () {
                      _hide();
                      widget.onDelete();
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );

    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (_) => overlay,
      child: CompositedTransformTarget(
        link: _link,
        child: SoftIconButton(
          icon: LucideIcons.moreHorizontal,
          size: 28,
          iconSize: 14,
          bg: cx.glassSubtle,
          active: _portal.isShowing,
          tooltip: '更多操作',
          onTap: _toggle,
        ),
      ),
    );
  }
}

class _MenuRow extends StatefulWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final color = widget.danger ? cx.bad : (_hover ? cx.text1 : cx.text1);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: _hover
                ? (widget.danger
                      ? cx.bad.withValues(alpha: 0.10)
                      : cx.accent.withValues(alpha: 0.10))
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 14,
                color: widget.danger ? cx.bad : cx.text2,
              ),
              const SizedBox(width: 8),
              Text(
                widget.label,
                style: context.text(
                  size: 12,
                  color: color,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileProfileMenuButton extends StatefulWidget {
  const _MobileProfileMenuButton({
    required this.updating,
    required this.onEditRaw,
    required this.onEditOverride,
    required this.onUpdate,
    required this.onDelete,
  });

  final bool updating;
  final VoidCallback onEditRaw;
  final VoidCallback onEditOverride;
  final VoidCallback onUpdate;
  final VoidCallback onDelete;

  @override
  State<_MobileProfileMenuButton> createState() =>
      _MobileProfileMenuButtonState();
}

class _MobileProfileMenuButtonState extends State<_MobileProfileMenuButton> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();

  void _toggle() {
    if (_portal.isShowing) {
      _portal.hide();
    } else {
      _portal.show();
    }
    setState(() {});
  }

  void _hide() {
    if (_portal.isShowing) {
      _portal.hide();
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final overlay = Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _hide,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomRight,
          followerAnchor: Alignment.topRight,
          offset: const Offset(4, 0),
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 192,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: cx.isDark ? const Color(0xFF242834) : Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: cx.isDark ? 0.55 : 0.22,
                    ),
                    blurRadius: 36,
                    spreadRadius: -6,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _MobileMenuRow(
                    icon: LucideIcons.fileCode2,
                    label: '编辑配置',
                    onTap: () {
                      _hide();
                      widget.onEditRaw();
                    },
                  ),
                  _MobileMenuRow(
                    icon: LucideIcons.layers,
                    label: '覆写配置',
                    divider: true,
                    onTap: () {
                      _hide();
                      widget.onEditOverride();
                    },
                  ),
                  _MobileMenuRow(
                    icon: LucideIcons.refreshCw,
                    label: widget.updating ? '正在更新...' : '更新订阅',
                    divider: true,
                    onTap: widget.updating
                        ? null
                        : () {
                            _hide();
                            widget.onUpdate();
                          },
                  ),
                  _MobileMenuRow(
                    icon: LucideIcons.trash2,
                    label: '删除',
                    danger: true,
                    onTap: () {
                      _hide();
                      widget.onDelete();
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );

    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (_) => overlay,
      child: CompositedTransformTarget(
        link: _link,
        child: SoftIconButton(
          icon: LucideIcons.moreVertical,
          size: 32,
          iconSize: 16,
          radius: 999,
          bg: cx.glassSubtle,
          active: _portal.isShowing,
          tooltip: '更多操作',
          onTap: _toggle,
        ),
      ),
    );
  }
}

class _MobileMenuRow extends StatefulWidget {
  const _MobileMenuRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.divider = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool divider;
  final bool danger;

  @override
  State<_MobileMenuRow> createState() => _MobileMenuRowState();
}

class _MobileMenuRowState extends State<_MobileMenuRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final danger = widget.danger;
    final fg = danger ? Colors.white : cx.text1;
    final iconColor = danger ? Colors.white : cx.text2;
    final background = danger
        ? const Color(0xFFDC2626)
        : (_hover ? cx.accent.withValues(alpha: 0.06) : Colors.transparent);
    return MouseRegion(
      cursor: widget.onTap == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          decoration: BoxDecoration(
            color: background,
            border: widget.divider
                ? Border(top: BorderSide(color: cx.borderSoft))
                : null,
          ),
          child: Opacity(
            opacity: danger && _hover ? 0.9 : 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Icon(widget.icon, size: 16, color: iconColor),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.label,
                      style: context.text(
                        size: 13,
                        weight: FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileProfileCard extends StatelessWidget {
  const _MobileProfileCard({
    required this.profile,
    required this.active,
    required this.updating,
    required this.nodes,
    required this.onSelect,
    required this.onEditRaw,
    required this.onEditOverride,
    required this.onUpdate,
    required this.onDelete,
  });

  final Profile profile;
  final bool active;
  final bool updating;
  final int nodes;
  final VoidCallback onSelect;
  final VoidCallback onEditRaw;
  final VoidCallback onEditOverride;
  final VoidCallback onUpdate;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return GlassCard(
      radius: 13,
      padding: const EdgeInsets.all(16),
      active: active,
      hoverable: true,
      onTap: onSelect,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: active ? cx.good : cx.borderStrong,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text(size: 14, weight: FontWeight.w700),
                      ),
                    ),
                    if (active) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cx.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '使用中',
                          style: context.text(
                            size: 10,
                            weight: FontWeight.w500,
                            color: cx.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _MobileProfileMenuButton(
                updating: updating,
                onEditRaw: onEditRaw,
                onEditOverride: onEditOverride,
                onUpdate: onUpdate,
                onDelete: onDelete,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(
                '$nodes 个节点',
                style: context.text(size: 11, color: cx.text3),
              ),
              const Spacer(),
              Text(
                '更新于 ${formatRelativeTime(profile.updatedAt)}',
                style: context.text(size: 11, color: cx.text3),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// YAML Editor
// -----------------------------------------------------------------------------

class ProfileEditorView extends StatefulWidget {
  const ProfileEditorView({
    super.key,
    required this.controller,
    required this.profile,
    required this.isOverride,
    required this.isMobile,
  });

  final AppController controller;
  final Profile profile;
  final bool isOverride;
  final bool isMobile;

  @override
  State<ProfileEditorView> createState() => _ProfileEditorViewState();
}

class _ProfileEditorViewState extends State<ProfileEditorView> {
  late final TextEditingController _text = TextEditingController(
    text: widget.isOverride
        ? widget.profile.overrideYaml
        : widget.profile.rawYaml,
  );
  late bool _overrideEnabled = widget.profile.overrideEnabled;
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final c = widget.controller;
    final wasRunning = c.running;
    try {
      if (widget.isOverride) {
        await c.saveProfile(
          profileId: widget.profile.id,
          overrideYaml: _text.text,
          overrideEnabled: _overrideEnabled,
        );
      } else {
        await c.saveProfile(profileId: widget.profile.id, rawYaml: _text.text);
      }
      if (!mounted) return;
      c.closeEditor();
      c.showToast(wasRunning ? '配置已保存并热重载' : '配置已保存，启动内核后生效');
    } catch (e) {
      if (!mounted) return;
      var message = e.toString();
      for (final prefix in [
        'FormatException: ',
        'ApiException: ',
        'Exception: ',
      ]) {
        if (message.startsWith(prefix)) {
          message = message.substring(prefix.length);
        }
      }
      c.showToast(message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = widget.controller;
    final title =
        '${widget.isOverride ? '覆写配置' : '编辑配置'} · ${widget.profile.name}';

    final editorCard = GlassCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isOverride) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '更新订阅后保留这里的配置',
                      style: context.text(size: 12, color: cx.text2),
                    ),
                  ),
                  MacSwitch(
                    scale: 0.84,
                    value: _overrideEnabled,
                    onChanged: (v) => setState(() => _overrideEnabled = v),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: cx.borderSoft),
            const SizedBox(height: 10),
          ],
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: cx.codeBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: TextField(
                controller: _text,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                cursorColor: cx.accent2,
                style: context.text(
                  size: 12,
                  color: cx.codeFg,
                  mono: true,
                  height: 1.65,
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.all(14),
                  isCollapsed: false,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              '保存后自动校验并热重载。',
              style: context.text(size: 11, color: cx.text3),
            ),
          ),
        ],
      ),
    );

    if (widget.isMobile) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SoftIconButton(
                  icon: LucideIcons.chevronLeft,
                  size: 32,
                  iconSize: 16,
                  radius: 999,
                  bg: cx.glassSubtle,
                  onTap: c.closeEditor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(
                      size: 16,
                      weight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PrimaryButton(
                  label: _saving ? '保存中...' : '保存',
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onTap: _saving ? null : _save,
                  enabled: !_saving,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(child: editorCard),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SoftButton(
                label: '返回',
                icon: LucideIcons.arrowLeft,
                onTap: c.closeEditor,
                height: 32,
                bg: cx.glassCard,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(size: 14, weight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 10),
              PrimaryButton(
                label: _saving ? '保存中...' : '保存并生效',
                icon: _saving ? null : LucideIcons.check,
                height: 32,
                onTap: _saving ? null : _save,
                enabled: !_saving,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(child: editorCard),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Add profile dialog
// -----------------------------------------------------------------------------

Future<void> showAddProfileModal(
  BuildContext context,
  AppController controller,
) {
  return showGlassDialog<void>(
    context: context,
    maxWidth: 440,
    builder: (dialogContext) => _AddProfileDialog(controller: controller),
  );
}

class _AddProfileDialog extends StatefulWidget {
  const _AddProfileDialog({required this.controller});

  final AppController controller;

  @override
  State<_AddProfileDialog> createState() => _AddProfileDialogState();
}

class _AddProfileDialogState extends State<_AddProfileDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  String _mode = 'url';
  String? _fileName;
  String? _fileContent;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['yaml', 'yml', 'txt'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final content = await PlatformAdapter.readPickedFile(
        file.path,
        file.bytes,
      );
      if (!mounted) return;
      setState(() {
        _fileName = file.name;
        _fileContent = content;
        _error = null;
        if (_name.text.trim().isEmpty) {
          _name.text = file.name.replaceFirst(
            RegExp(r'\.(ya?ml|txt)$', caseSensitive: false),
            '',
          );
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '读取文件失败：$e');
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final c = widget.controller;
    final name = _name.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_mode == 'url') {
        final url = _url.text.trim();
        if (url.isEmpty) {
          throw Exception('请输入订阅 URL');
        }
        await c.addUrlProfile(name: name, url: url);
      } else {
        if (_fileContent == null) {
          throw Exception('请选择本地配置文件');
        }
        await c.addLocalProfile(name: name, content: _fileContent!);
      }
      if (!mounted) return;
      final importedName = c.activeProfileOrNull?.name ?? '';
      Navigator.of(context).pop();
      c.showToast('已导入 $importedName 并生效');
    } catch (e) {
      if (!mounted) return;
      var message = e.toString();
      for (final prefix in [
        'Exception: ',
        'FormatException: ',
        'SubscriptionFetchException: ',
        'ApiException: ',
      ]) {
        if (message.startsWith(prefix)) {
          message = message.substring(prefix.length);
        }
      }
      setState(() => _error = message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '添加配置',
                  style: context.text(size: 14, weight: FontWeight.w600),
                ),
              ),
              SoftIconButton(
                icon: LucideIcons.x,
                size: 26,
                iconSize: 14,
                bg: Colors.transparent,
                onTap: _busy ? null : () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 14),
          AppleSegmented<String>(
            items: const [
              SegItem(value: 'url', label: '订阅链接'),
              SegItem(value: 'file', label: '本地文件'),
            ],
            value: _mode,
            height: 30,
            onChanged: (v) {
              if (_busy) return;
              setState(() {
                _mode = v;
                _error = null;
              });
            },
          ),
          const SizedBox(height: 14),
          Text(
            '配置名称',
            style: context.text(
              size: 12,
              weight: FontWeight.w500,
              color: cx.text2,
            ),
          ),
          const SizedBox(height: 6),
          _DialogInput(controller: _name, hint: '例如：HomeLab-JP'),
          const SizedBox(height: 12),
          if (_mode == 'url') ...[
            Text(
              '订阅 URL',
              style: context.text(
                size: 12,
                weight: FontWeight.w500,
                color: cx.text2,
              ),
            ),
            const SizedBox(height: 6),
            _DialogInput(
              controller: _url,
              hint: 'https://sub.example.com/mihomo.yaml',
              mono: true,
              keyboardType: TextInputType.url,
            ),
          ] else ...[
            Text(
              '选择配置文件',
              style: context.text(
                size: 12,
                weight: FontWeight.w500,
                color: cx.text2,
              ),
            ),
            const SizedBox(height: 6),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _busy ? null : _pickFile,
                child: Container(
                  height: 94,
                  decoration: BoxDecoration(
                    color: cx.glassSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: cx.borderStrong),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.fileUp, size: 20, color: cx.text2),
                      const SizedBox(height: 6),
                      Text(
                        _fileName ?? '点击选择本地配置文件',
                        style: context.text(size: 12, weight: FontWeight.w500),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _fileName == null
                            ? '支持 YAML / YML / TXT'
                            : '${((_fileContent?.length ?? 0) / 1024).ceil()} KB · 已就绪',
                        style: context.text(size: 11, color: cx.text3),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cx.bad.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _error!,
                style: context.text(size: 11, color: cx.bad, height: 1.4),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SoftButton(
                label: '取消',
                bg: cx.glassSubtle,
                border: false,
                height: 32,
                onTap: _busy ? null : () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              PrimaryButton(
                label: _busy ? '导入中...' : '导入并热重载',
                height: 32,
                enabled: !_busy,
                onTap: _save,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DialogInput extends StatelessWidget {
  const _DialogInput({
    required this.controller,
    required this.hint,
    this.mono = false,
    this.keyboardType,
  });

  final TextEditingController controller;
  final String hint;
  final bool mono;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      cursorColor: cx.accent,
      style: context.text(
        size: 13,
        mono: mono,
        color: cx.text1,
        weight: FontWeight.w500,
      ),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: cx.glassSubtle,
        hintText: hint,
        hintStyle: context.text(size: 12, color: cx.text3),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.borderSoft),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: cx.accent, width: 1.2),
        ),
      ),
    );
  }
}
