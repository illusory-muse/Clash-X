import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';

class _MenuPosition extends SingleChildLayoutDelegate {
  const _MenuPosition(this.anchor, this.offset, this.insets);
  final Rect anchor;
  final Offset offset;
  final EdgeInsets insets;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(insets + const EdgeInsets.all(8));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final safe = (insets + const EdgeInsets.all(8)).deflateRect(
      Offset.zero & size,
    );
    final below = anchor.bottom + offset.dy;
    final above = anchor.top - offset.dy - childSize.height;
    final y = below + childSize.height <= safe.bottom ? below : above;
    return Offset(
      (anchor.right + offset.dx - childSize.width)
          .clamp(safe.left, safe.right - childSize.width)
          .toDouble(),
      y.clamp(safe.top, safe.bottom - childSize.height).toDouble(),
    );
  }

  @override
  bool shouldRelayout(_MenuPosition old) =>
      old.anchor != anchor || old.offset != offset || old.insets != insets;
}

class _ProfileMenu extends StatefulWidget {
  const _ProfileMenu({
    required this.mobile,
    required this.updating,
    required this.onEdit,
    required this.onPreview,
    required this.onUpdate,
    required this.onDelete,
  });

  final bool mobile;
  final bool updating;
  final VoidCallback onEdit;
  final VoidCallback onPreview;
  final VoidCallback? onUpdate;
  final VoidCallback onDelete;

  @override
  State<_ProfileMenu> createState() => _ProfileMenuState();
}

class _ProfileMenuState extends State<_ProfileMenu> {
  final _portal = OverlayPortalController();

  void _dismiss() => setState(_portal.hide);

  @override
  Widget build(BuildContext context) {
    final mobile = widget.mobile;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: (context, info) {
        final anchor = MatrixUtils.transformRect(
          info.childPaintTransform,
          Offset.zero & info.childSize,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _dismiss,
            ),
            CustomSingleChildLayout(
              delegate: _MenuPosition(
                anchor,
                mobile ? const Offset(4, 0) : const Offset(0, 6),
                MediaQuery.paddingOf(context),
              ),
              child: SingleChildScrollView(child: _menu(context)),
            ),
          ],
        );
      },
      child: SoftIconButton(
        icon: mobile ? LucideIcons.moreVertical : LucideIcons.moreHorizontal,
        size: mobile ? 32 : 28,
        iconSize: mobile ? 16 : 14,
        radius: mobile ? 999 : 8,
        active: _portal.isShowing,
        tooltip: '更多操作',
        onTap: () => setState(_portal.toggle),
      ),
    );
  }

  Widget _menu(BuildContext context) {
    final mobile = widget.mobile;
    final cx = context.cx;
    Widget row(
      IconData icon,
      String label,
      VoidCallback? action, {
      bool divider = false,
      bool danger = false,
    }) => _MenuRow(
      icon: icon,
      label: label,
      mobile: mobile,
      divider: mobile && divider,
      danger: danger,
      onTap: action == null
          ? null
          : () {
              _dismiss();
              action();
            },
    );
    return Material(
      color: Colors.transparent,
      child: Container(
        width: mobile ? 192 : 164,
        padding: mobile ? null : const EdgeInsets.all(6),
        clipBehavior: mobile ? Clip.antiAlias : Clip.none,
        decoration: BoxDecoration(
          color: cx.isDark ? const Color(0xFF242834) : Colors.white,
          borderRadius: BorderRadius.circular(mobile ? 16 : 12),
          border: mobile ? null : Border.all(color: cx.borderSoft),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: cx.isDark
                    ? 0.55
                    : mobile
                    ? 0.22
                    : 0.16,
              ),
              blurRadius: mobile ? 36 : 28,
              spreadRadius: -6,
              offset: Offset(0, mobile ? 14 : 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row(LucideIcons.fileCode2, '编辑', widget.onEdit),
            row(LucideIcons.eye, '预览', widget.onPreview, divider: true),
            if (widget.onUpdate != null)
              row(
                LucideIcons.refreshCw,
                widget.updating ? '正在更新...' : '更新',
                widget.updating ? null : widget.onUpdate,
                divider: true,
              ),
            if (!mobile)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Divider(height: 1, color: cx.borderSoft),
              ),
            row(LucideIcons.trash2, '删除', widget.onDelete, danger: true),
          ],
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    required this.mobile,
    required this.divider,
    required this.danger,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool mobile;
  final bool divider;
  final bool danger;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final solid = mobile && danger;
    final dangerColor = solid ? Colors.white : cx.bad;
    return HoverRegion(
      onTap: onTap,
      builder: (context, hover) => Container(
        decoration: BoxDecoration(
          color: solid
              ? const Color(0xFFDC2626)
              : hover
              ? (danger ? cx.bad : cx.accent).withValues(
                  alpha: mobile ? 0.06 : 0.10,
                )
              : Colors.transparent,
          borderRadius: mobile ? null : BorderRadius.circular(8),
          border: divider
              ? Border(top: BorderSide(color: cx.borderSoft))
              : null,
        ),
        child: Opacity(
          opacity: solid && hover ? 0.9 : 1,
          child: Padding(
            padding: mobile
                ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
                : const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              spacing: mobile ? 12 : 8,
              children: [
                Icon(
                  icon,
                  size: mobile ? 16 : 14,
                  color: danger ? dangerColor : cx.text2,
                ),
                Expanded(
                  child: Text(
                    label,
                    style: context.text(
                      size: mobile ? 13 : 12,
                      weight: FontWeight.w500,
                      color: danger ? dangerColor : cx.text1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ProfileCard extends StatelessWidget {
  const ProfileCard({
    super.key,
    required this.mobile,
    required this.profile,
    required this.active,
    required this.updating,
    required this.nodes,
    required this.onSelect,
    required this.onUpdate,
    required this.onEdit,
    required this.onPreview,
    required this.onDelete,
  });

  final bool mobile;
  final Profile profile;
  final bool active;
  final bool updating;
  final int nodes;
  final VoidCallback onSelect;
  final VoidCallback onUpdate;
  final VoidCallback onEdit;
  final VoidCallback onPreview;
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
              if (mobile) ...[
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: active ? cx.good : cx.borderStrong,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  profile.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text(
                    size: 14,
                    weight: mobile ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (!mobile) ...[
                if (profile.isSubscription)
                  SoftIconButton(
                    icon: LucideIcons.refreshCw,
                    tooltip: '更新订阅',
                    // Keep the tap inside the button, not the profile selector.
                    onTap: updating ? () {} : onUpdate,
                  ),
                const SizedBox(width: 4),
              ],
              _ProfileMenu(
                mobile: mobile,
                updating: updating,
                onEdit: onEdit,
                onPreview: onPreview,
                onUpdate: mobile && profile.isSubscription ? onUpdate : null,
                onDelete: onDelete,
              ),
            ],
          ),
          SizedBox(height: mobile ? 12 : 14),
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
