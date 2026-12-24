import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../models/models.dart';
import '../../../theme/cx_theme.dart';
import '../../../utils/format.dart';
import '../../widgets/common.dart';

const _menuButtonSize = 32.0;
const _menuTouchPadding = (kMinInteractiveDimension - _menuButtonSize) / 2;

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
          .clamp(safe.left, math.max(safe.left, safe.right - childSize.width))
          .toDouble(),
      y
          .clamp(safe.top, math.max(safe.top, safe.bottom - childSize.height))
          .toDouble(),
    );
  }

  @override
  bool shouldRelayout(_MenuPosition old) =>
      old.anchor != anchor || old.offset != offset || old.insets != insets;
}

class _ProfileMenu extends StatefulWidget {
  const _ProfileMenu({
    required this.mobile,
    required this.tablet,
    required this.onEdit,
    required this.onPreview,
    required this.onUpdate,
    required this.onDelete,
  });

  final bool mobile;
  final bool tablet;
  final VoidCallback onEdit;
  final VoidCallback onPreview;
  final VoidCallback? onUpdate;
  final VoidCallback? onDelete;

  @override
  State<_ProfileMenu> createState() => _ProfileMenuState();
}

class _ProfileMenuState extends State<_ProfileMenu> {
  final _portal = OverlayPortalController();

  void _dismiss() => setState(_portal.hide);

  @override
  Widget build(BuildContext context) {
    final mobile = widget.mobile;
    final touchPadding = widget.tablet ? _menuTouchPadding : 0.0;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: (context, info) {
        final anchor = MatrixUtils.transformRect(
          info.childPaintTransform,
          Offset.zero & info.childSize,
        );
        return PopScope<Object?>(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _dismiss();
          },
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _dismiss,
            },
            child: FocusScope(
              child: Focus(
                autofocus: true,
                // A keyboard command can open a dialog without tapping outside.
                onFocusChange: (focused) {
                  if (!focused && _portal.isShowing) _dismiss();
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _dismiss,
                    ),
                    CustomSingleChildLayout(
                      delegate: _MenuPosition(
                        anchor.deflate(touchPadding),
                        mobile ? const Offset(4, 0) : const Offset(0, 6),
                        // The anchor is in overlay coordinates. The card's
                        // own SafeArea has already removed the system bars.
                        MediaQuery.paddingOf(Overlay.of(context).context),
                      ),
                      child: SingleChildScrollView(child: _menu(context)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      child: SoftIconButton(
        icon: LucideIcons.moreVertical,
        size: mobile ? kMinInteractiveDimension : _menuButtonSize,
        touchPadding: touchPadding,
        iconSize: 16,
        radius: 8,
        bg: Colors.transparent,
        hoverBg: context.cx.accent.withValues(alpha: 0.10),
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
      touch: mobile || widget.tablet,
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
              row(LucideIcons.refreshCw, '更新', widget.onUpdate, divider: true),
            if (widget.onDelete != null) ...[
              if (!mobile)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Divider(height: 1, color: cx.borderSoft),
                ),
              row(LucideIcons.trash2, '删除', widget.onDelete, danger: true),
            ],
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
    required this.touch,
    required this.divider,
    required this.danger,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool mobile;
  final bool touch;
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
        constraints: touch
            ? const BoxConstraints(minHeight: kMinInteractiveDimension)
            : null,
        alignment: Alignment.centerLeft,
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

class ProfileUpdateSpinner extends StatelessWidget {
  const ProfileUpdateSpinner({super.key});

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Tooltip(
      message: '更新中...',
      child: SizedBox(
        width: 32,
        height: 32,
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              backgroundColor: cx.borderStrong,
              valueColor: AlwaysStoppedAnimation(cx.accent),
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
    this.tablet = false,
    required this.profile,
    required this.active,
    required this.updating,
    required this.onSelect,
    required this.onUpdate,
    required this.onEdit,
    required this.onPreview,
    required this.onDelete,
  });

  final bool mobile;
  final bool tablet;
  final Profile profile;
  final bool active;
  final bool updating;
  final VoidCallback? onSelect;
  final VoidCallback? onUpdate;
  final VoidCallback onEdit;
  final VoidCallback onPreview;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    // Keep the desktop card geometry by extending the hit area into the
    // existing margins, leaving the text and icon at their original centers.
    final extra = tablet ? _menuTouchPadding : 0.0;
    final name = Text(
      profile.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.text(size: 14, weight: FontWeight.w600),
    );
    return GlassCard(
      radius: 13,
      padding: EdgeInsets.fromLTRB(16, 14 - extra, 16 - extra, 14 - extra),
      active: active,
      hoverable: true,
      onTap: onSelect,
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: extra),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mobile)
                    name
                  else
                    Tooltip(
                      message: profile.name,
                      excludeFromSemantics: true,
                      child: name,
                    ),
                  const SizedBox(height: 4),
                  Text(
                    formatRelativeTime(profile.updatedAt),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text(size: 11, color: cx.text3),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(width: 12 - extra),
          if (updating)
            Padding(
              padding: EdgeInsets.all(mobile || tablet ? _menuTouchPadding : 0),
              child: const ProfileUpdateSpinner(),
            )
          else
            _ProfileMenu(
              mobile: mobile,
              tablet: tablet,
              onEdit: onEdit,
              onPreview: onPreview,
              onUpdate: profile.isSubscription ? onUpdate : null,
              onDelete: onDelete,
            ),
        ],
      ),
    );
  }
}
