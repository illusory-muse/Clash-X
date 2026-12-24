import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import 'buttons.dart';

const IconData cxIconControl = LucideIcons.slidersHorizontal;
const IconData cxIconProxies = LucideIcons.globe;
const IconData cxIconProfiles = LucideIcons.fileCode2;
const IconData cxIconConnections = LucideIcons.arrowLeftRight;
const IconData cxIconLogs = LucideIcons.terminal;
const IconData cxIconHome = LucideIcons.house;
const IconData cxIconPerApp = LucideIcons.layers;
const IconData cxIconTools = LucideIcons.layoutGrid;

class DesktopWindowRequest extends Notification {
  const DesktopWindowRequest.close() : quit = false;
  const DesktopWindowRequest.quit() : quit = true;

  final bool quit;
}

/// The current window in logical pixels, independent of the keyboard inset.
/// A landscape phone is still compact. A tablet in split screen can be too.
bool usesBottomNavigation(BuildContext context, AppController c) => c.isAndroid
    ? context.compactWindow
    : c.isWeb && c.supportsProfiles && c.previewShell == 'mobile';

/// Shared by configuration previews, editors and per-app routing.
class SecondaryPageHeader extends StatelessWidget {
  const SecondaryPageHeader({
    super.key,
    required this.title,
    required this.onBack,
    this.compact = false,
    this.touchPadding = 0,
    this.action,
  });

  static const buttonHeight = 32.0;
  static const tabletPadding = (kMinInteractiveDimension - buttonHeight) / 2;

  final String title;
  final VoidCallback? onBack;
  final bool compact;
  final double touchPadding;
  final Widget? action;

  Widget _back() {
    if (compact) {
      return SoftIconButton(
        icon: LucideIcons.chevronLeft,
        size: buttonHeight,
        iconSize: 16,
        radius: 999,
        tooltip: '返回',
        onTap: onBack,
      );
    }
    final button = SoftButton(
      label: '返回',
      icon: LucideIcons.arrowLeft,
      onTap: onBack,
      height: buttonHeight,
      touchPadding: touchPadding,
    );
    return touchPadding == 0
        ? button
        : Tooltip(message: '返回', excludeFromSemantics: true, child: button);
  }

  @override
  Widget build(BuildContext context) => Row(
    spacing: compact ? 8 : 10,
    children: [
      _back(),
      Expanded(
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text(
            size: compact ? 16 : 14,
            weight: compact ? FontWeight.w700 : FontWeight.w600,
            letterSpacing: compact ? -0.2 : null,
          ),
        ),
      ),
      ?action,
    ],
  );
}

/// Bottom offset for mobile FABs inside the body area, which already reserves
/// the floating navigation bar and its spacing.
const double mobileFabBottom = 0;
const double mobileNavigationSpace = 84;

/// Space below the tab body reserved by the shell. Keep the full screen IME
/// inset in MediaQuery for text fields, dialogs and the full-screen editor.
class MobileListInsets extends InheritedWidget {
  const MobileListInsets({
    super.key,
    required this.bottom,
    required super.child,
  });

  final double bottom;

  @override
  bool updateShouldNotify(MobileListInsets oldWidget) =>
      oldWidget.bottom != bottom;
}

/// Only the part of the keyboard overlapping the list needs scroll padding.
double mobileKeyboardInset(BuildContext context, {double pageMargin = 0}) {
  final reserved = context
      .dependOnInheritedWidgetOfExactType<MobileListInsets>();
  if (reserved == null) return 0;
  final overlap =
      MediaQuery.viewInsetsOf(context).bottom - reserved.bottom - pageMargin;
  return overlap > 0 ? overlap : 0;
}
