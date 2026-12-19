import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';

class ProfileMenuButton extends StatefulWidget {
  const ProfileMenuButton({
    super.key,
    required this.onEditRaw,
    required this.onEditOverride,
    required this.onDelete,
  });

  final VoidCallback onEditRaw;
  final VoidCallback onEditOverride;
  final VoidCallback onDelete;

  @override
  State<ProfileMenuButton> createState() => _ProfileMenuButtonState();
}

class _ProfileMenuButtonState extends State<ProfileMenuButton> {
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


class DesktopProfileCard extends StatelessWidget {
  const DesktopProfileCard({
    super.key,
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
              ProfileMenuButton(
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


class MobileProfileCard extends StatelessWidget {
  const MobileProfileCard({
    super.key,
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

