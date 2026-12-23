import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../theme/cx_theme.dart';
import '../app_scope.dart';
import '../views/profiles/profile_editor_view.dart';
import '../widgets/app_logo.dart';
import '../widgets/common.dart';
import 'wide_shell.dart';

enum DesktopStyle {
  macos(captionHeight: 20, contentTop: 0),
  // The Windows caption overlaps 8 dp of the page's top padding.
  windows(captionHeight: 32, contentTop: 24),
  linux(captionHeight: 36, contentTop: 36);

  const DesktopStyle({required this.captionHeight, required this.contentTop});

  final double captionHeight;
  final double contentTop;
}

/// The browser can preview any desktop frame without a native window.
bool _hasWindow(BuildContext context) =>
    !kIsWeb &&
    AppScope.read(context).isDesktopNative &&
    switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => false,
    };

class DesktopShell extends StatelessWidget {
  const DesktopShell({super.key, required this.style});

  final DesktopStyle style;

  static DesktopStyle styleForPlatform() => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => DesktopStyle.macos,
    TargetPlatform.windows => DesktopStyle.windows,
    _ => DesktopStyle.linux,
  };

  @override
  Widget build(BuildContext context) {
    final mac = style == DesktopStyle.macos;
    final linux = style == DesktopStyle.linux;
    return WideShell(
      sidebar: style == DesktopStyle.windows
          ? SidebarStyle.windows
          : SidebarStyle.desktop,
      // Full-pane backdrop filters can obscure the UI on Linux software GL.
      blur: !(_hasWindow(context) && linux),
      leading: _DragArea(
        child: mac
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 7,
                  children: [
                    _WindowButton(_WindowAction.close, DesktopStyle.macos),
                    _WindowButton(_WindowAction.minimize, DesktopStyle.macos),
                    _WindowButton(_WindowAction.maximize, DesktopStyle.macos),
                  ],
                ),
              )
            : const Padding(
                padding: EdgeInsets.only(top: 14, bottom: 16),
                child: Center(child: AppLogo(size: 28)),
              ),
      ),
      frame: (content) => Stack(
        children: [
          Positioned.fill(
            top: style.contentTop,
            child: _DesktopEditorOverlay(child: content),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: style.captionHeight,
            child: Row(
              children: [
                const Expanded(
                  child: _DragArea(
                    doubleTapMaximize: true,
                    child: SizedBox.expand(),
                  ),
                ),
                if (!mac)
                  Padding(
                    padding: EdgeInsets.only(right: linux ? 16 : 0),
                    child: Row(
                      spacing: linux ? 6 : 0,
                      children: [
                        _WindowButton(_WindowAction.minimize, style),
                        _WindowButton(_WindowAction.maximize, style),
                        _WindowButton(_WindowAction.close, style),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopEditorOverlay extends StatelessWidget {
  const _DesktopEditorOverlay({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final profile = c.editingProfile;
    final editor = c.editorSession;
    return CxSlideOverlay(
      overlayKey: editor,
      overlay: profile == null || editor == null
          ? null
          : GlassBlur(
              color: context.cx.glassContent,
              blur: 22,
              child: ProfileEditorView(
                controller: c,
                profile: profile,
                session: editor,
                isMobile: false,
              ),
            ),
      child: child,
    );
  }
}

Future<void> _toggleMaximize() async {
  if (await windowManager.isMaximized()) {
    await windowManager.unmaximize();
  } else {
    await windowManager.maximize();
  }
}

class _DragArea extends StatelessWidget {
  const _DragArea({required this.child, this.doubleTapMaximize = false});

  final Widget child;
  final bool doubleTapMaximize;

  @override
  Widget build(BuildContext context) {
    if (!_hasWindow(context)) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => unawaited(windowManager.startDragging()),
      onDoubleTap: doubleTapMaximize ? _toggleMaximize : null,
      child: child,
    );
  }
}

enum _WindowAction {
  close('关闭', LucideIcons.x, Color(0xFFFF5F57)),
  minimize('最小化', LucideIcons.minus, Color(0xFFFEBC2E)),
  maximize('最大化 / 还原', LucideIcons.square, Color(0xFF28C840));

  const _WindowAction(this.label, this.icon, this.dotColor);

  final String label;
  final IconData icon;
  final Color dotColor;

  void invoke(BuildContext context) {
    switch (this) {
      case close:
        const DesktopWindowRequest.close().dispatch(context);
      case minimize:
        unawaited(windowManager.minimize());
      case maximize:
        unawaited(_toggleMaximize());
    }
  }
}

class _WindowButton extends StatelessWidget {
  const _WindowButton(this.action, this.style);

  final _WindowAction action;
  final DesktopStyle style;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: action.label,
    child: HoverRegion(
      onTap: _hasWindow(context) ? () => action.invoke(context) : null,
      builder: (context, hover) => style == DesktopStyle.macos
          ? _trafficLight(hover)
          : _captionButton(context, hover),
    ),
  );

  Widget _trafficLight(bool hover) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      color: hover ? action.dotColor : action.dotColor.withValues(alpha: 0.95),
      shape: BoxShape.circle,
      border: Border.all(
        color: Colors.black.withValues(alpha: 0.08),
        width: 0.5,
      ),
    ),
    child: hover
        ? Icon(
            action == _WindowAction.maximize ? LucideIcons.plus : action.icon,
            size: 6,
            color: Colors.black.withValues(alpha: 0.55),
          )
        : null,
  );

  Widget _captionButton(BuildContext context, bool hover) {
    final cx = context.cx;
    final close = action == _WindowAction.close;
    final linux = style == DesktopStyle.linux;
    final maximize = action == _WindowAction.maximize;
    final background = close
        ? const Color(0xFFE81123)
        : (cx.isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.05));
    final closeColor = linux ? cx.bad : Colors.white;
    final hoverColor = close ? closeColor : cx.text1;
    final iconSize = linux ? 10.0 : 12.0;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: linux ? 20 : 46,
      height: linux ? 20 : 32,
      alignment: Alignment.center,
      decoration: linux
          ? BoxDecoration(color: cx.glassSubtle, shape: BoxShape.circle)
          : BoxDecoration(
              color: hover ? background : background.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(4),
            ),
      child: Icon(
        action.icon,
        size: maximize ? iconSize - 2 : iconSize,
        color: hover ? hoverColor : cx.text3,
      ),
    );
  }
}
