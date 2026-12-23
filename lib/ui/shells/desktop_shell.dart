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

enum DesktopStyle { macos, windows, linux }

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
    return WideShell(
      windowsRail: style == DesktopStyle.windows,
      // Full-pane backdrop filters can obscure the UI on Linux software GL.
      blur: !(_hasWindow(context) && style == DesktopStyle.linux),
      leading: _DragArea(
        child: mac
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 7,
                  children: [
                    _WindowButton(_WindowAction.close, mac: true),
                    _WindowButton(_WindowAction.minimize, mac: true),
                    _WindowButton(_WindowAction.maximize, mac: true),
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
          // The 32 dp caption overlaps 8 dp of the page's top padding.
          Positioned.fill(
            top: mac ? 0 : 24,
            child: _DesktopEditorOverlay(child: content),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: mac ? 20 : 32,
            child: Row(
              children: [
                const Expanded(
                  child: _DragArea(
                    doubleTapMaximize: true,
                    child: SizedBox.expand(),
                  ),
                ),
                if (!mac) ...const [
                  _WindowButton(_WindowAction.minimize),
                  _WindowButton(_WindowAction.maximize),
                  _WindowButton(_WindowAction.close),
                ],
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
  const _WindowButton(this.action, {this.mac = false});

  final _WindowAction action;
  final bool mac;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: action.label,
    child: HoverRegion(
      onTap: _hasWindow(context) ? () => action.invoke(context) : null,
      builder: (context, hover) =>
          mac ? _trafficLight(hover) : _captionButton(context, hover),
    ),
  );

  Widget _trafficLight(bool hover) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      color: action.dotColor,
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
    final background = close ? const Color(0xFFE81123) : cx.glassSubtle;
    final foreground = !hover
        ? cx.text3
        : close
        ? Colors.white
        : cx.text1;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 46,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: hover ? background : background.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Icon(
        action.icon,
        size: action == _WindowAction.maximize ? 10 : 12,
        color: foreground,
      ),
    );
  }
}
