import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_controller.dart';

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
    ? MediaQuery.sizeOf(context).shortestSide < 600
    : c.isWeb && c.supportsProfiles && c.previewShell == 'mobile';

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
  final overlap =
      MediaQuery.viewInsetsOf(context).bottom -
      (reserved == null ? 0 : reserved.bottom + pageMargin);
  return overlap > 0 ? overlap : 0;
}
