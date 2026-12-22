import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../../utils/format.dart';
import '../app_scope.dart';
import '../views/profiles/profile_editor_dismissal.dart';
import '../widgets/app_logo.dart';
import '../widgets/common.dart';
import 'wide_content.dart';

enum DesktopStyle { macos, windows, linux }

void _closeWindow(BuildContext context) {
  if (!kIsWeb) const DesktopWindowRequest.close().dispatch(context);
}

void _minimizeWindow() {
  if (!kIsWeb) unawaited(windowManager.minimize());
}

void _startWindowDrag() {
  if (!kIsWeb) unawaited(windowManager.startDragging());
}

class DesktopShell extends StatelessWidget {
  const DesktopShell({super.key, required this.style});

  final DesktopStyle style;

  static DesktopStyle styleForPlatform() {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return DesktopStyle.macos;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return DesktopStyle.windows;
    }
    return DesktopStyle.linux;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final sidebarWidth = style == DesktopStyle.windows ? 72.0 : 74.0;
    // Linux software GL can present just the backdrop during a full-pane
    // filter pass. These two panes sit over a smooth, static mesh only.
    Widget pane(Color color, double blur, Widget child) =>
        !kIsWeb && style == DesktopStyle.linux
        ? ColoredBox(color: color, child: child)
        : GlassBlur(color: color, blur: blur, child: child);

    return Row(
      children: [
        SizedBox(
          width: sidebarWidth - 1,
          child: pane(
            context.cx.glassSidebar,
            32,
            _Sidebar(style: style, controller: c),
          ),
        ),
        Container(width: 1, color: context.cx.borderSoft),
        Expanded(
          child: pane(context.cx.glassContent, 22, _ContentArea(style: style)),
        ),
      ],
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.style, required this.controller});

  final DesktopStyle style;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final c = controller;
    final versionLabel = formatMihomoVersion(c.coreVersion);

    return Column(
      children: [
        if (style == DesktopStyle.macos)
          _MacTrafficLights()
        else
          const Padding(
            padding: EdgeInsets.only(top: 14, bottom: 16),
            child: _DragArea(child: AppLogo(size: 28)),
          ),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: style == DesktopStyle.windows ? 6 : 8,
            ),
            child: Column(
              spacing: 6,
              children: [
                for (final (tab, label, icon) in wideNavigation)
                  _RailItem(
                    icon: icon,
                    label: label,
                    active: c.activeTab == tab,
                    style: style,
                    onTap: () => selectTab(context, c, tab),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 4),
          child: SoftIconButton(
            tooltip: c.settings.darkMode ? '切换为浅色外观' : '切换为深色外观',
            icon: c.settings.darkMode ? LucideIcons.sun : LucideIcons.moon,
            bg: Colors.transparent,
            onTap: c.toggleTheme,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Tooltip(
            message: 'Mihomo 内核 ${c.coreVersion.isEmpty ? '' : c.coreVersion}',
            child: Text(
              versionLabel.length > 9
                  ? versionLabel.substring(0, 9)
                  : versionLabel,
              style: context.text(size: 11, color: cx.text3, mono: true),
            ),
          ),
        ),
      ],
    );
  }
}

class _MacTrafficLights extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return _DragArea(
      child: Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 18),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _TrafficDot(
              color: const Color(0xFFFF5F57),
              icon: LucideIcons.x,
              tooltip: '关闭',
              onTap: () => _closeWindow(context),
            ),
            const SizedBox(width: 7),
            _TrafficDot(
              color: const Color(0xFFFEBC2E),
              icon: LucideIcons.minus,
              tooltip: '最小化',
              onTap: _minimizeWindow,
            ),
            const SizedBox(width: 7),
            _TrafficDot(
              color: const Color(0xFF28C840),
              icon: LucideIcons.plus,
              tooltip: '最大化 / 还原',
              onTap: _toggleMaximize,
            ),
          ],
        ),
      ),
    );
  }
}

class _TrafficDot extends StatelessWidget {
  const _TrafficDot({
    required this.color,
    required this.icon,
    required this.onTap,
    required this.tooltip,
  });

  final Color color;
  final IconData icon;
  final VoidCallback onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: HoverRegion(
      onTap: onTap,
      builder: (context, hover) => Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          color: hover ? color : color.withValues(alpha: 0.95),
          shape: BoxShape.circle,
          border: Border.all(
            color: Colors.black.withValues(alpha: 0.08),
            width: 0.5,
          ),
        ),
        child: hover
            ? Icon(icon, size: 6, color: Colors.black.withValues(alpha: 0.55))
            : null,
      ),
    ),
  );
}

class _DragArea extends StatelessWidget {
  const _DragArea({required this.child, this.doubleTapMaximize = false});

  final Widget child;
  final bool doubleTapMaximize;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => _startWindowDrag(),
      onDoubleTap: doubleTapMaximize ? _toggleMaximize : null,
      child: child,
    );
  }
}

Future<void> _toggleMaximize() async {
  if (kIsWeb) return;
  if (await windowManager.isMaximized()) {
    await windowManager.unmaximize();
  } else {
    await windowManager.maximize();
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.style,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final DesktopStyle style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverRegion(
    onTap: onTap,
    builder: (context, hover) {
      final cx = context.cx;
      final windows = style == DesktopStyle.windows;
      final Color bg;
      final Color fg;
      if (windows) {
        bg = active || hover
            ? cx.glassSubtle
            : cx.glassSubtle.withValues(alpha: 0);
        fg = active || hover ? cx.text1 : cx.text2;
      } else {
        bg = active
            ? cx.accentSoft
            : (hover ? cx.glassSubtle : cx.accentSoft.withValues(alpha: 0));
        fg = active ? cx.accent : (hover ? cx.text1 : cx.text2);
      }
      return AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(windows ? 6 : 12),
        ),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            if (windows && active)
              Positioned(
                left: -6,
                top: 8,
                bottom: 8,
                child: Container(
                  width: 3,
                  decoration: BoxDecoration(
                    color: cx.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: fg),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: context.text(
                    size: 11,
                    weight: active ? FontWeight.w600 : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _ContentArea extends StatelessWidget {
  const _ContentArea({required this.style});

  final DesktopStyle style;

  @override
  Widget build(BuildContext context) {
    const content = WideContent();
    if (style == DesktopStyle.macos) {
      return Stack(
        children: [
          Positioned.fill(child: content),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 20,
            child: _DragArea(
              doubleTapMaximize: true,
              child: const SizedBox.expand(),
            ),
          ),
        ],
      );
    }
    if (style == DesktopStyle.windows) {
      // Match the Windows mockup: the caption overlays the top 8 px of the
      // content viewport so pages start at the compact title-bar offset.
      return Stack(
        children: [
          Positioned.fill(top: 24, child: content),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 32,
            child: Row(
              children: [
                const Expanded(
                  child: _DragArea(
                    doubleTapMaximize: true,
                    child: SizedBox.expand(),
                  ),
                ),
                _WinCaptionButton(
                  icon: LucideIcons.minus,
                  size: 12,
                  onTap: _minimizeWindow,
                ),
                _WinCaptionButton(
                  icon: LucideIcons.square,
                  size: 10,
                  onTap: _toggleMaximize,
                ),
                _WinCaptionButton(
                  icon: LucideIcons.x,
                  size: 12,
                  close: true,
                  onTap: () => _closeWindow(context),
                ),
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        SizedBox(
          height: 36,
          child: Row(
            children: [
              const Expanded(
                child: _DragArea(
                  doubleTapMaximize: true,
                  child: SizedBox.expand(),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Row(
                  children: [
                    _LinuxCaptionButton(
                      icon: LucideIcons.minus,
                      size: 10,
                      onTap: _minimizeWindow,
                    ),
                    const SizedBox(width: 6),
                    _LinuxCaptionButton(
                      icon: LucideIcons.square,
                      size: 8,
                      onTap: _toggleMaximize,
                    ),
                    const SizedBox(width: 6),
                    _LinuxCaptionButton(
                      icon: LucideIcons.x,
                      size: 10,
                      close: true,
                      onTap: () => _closeWindow(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(child: content),
      ],
    );
  }
}

class _WinCaptionButton extends StatelessWidget {
  const _WinCaptionButton({
    required this.icon,
    required this.size,
    required this.onTap,
    this.close = false,
  });

  final IconData icon;
  final double size;
  final VoidCallback onTap;
  final bool close;

  @override
  Widget build(BuildContext context) => HoverRegion(
    onTap: onTap,
    builder: (context, hover) {
      final cx = context.cx;
      final hoverBg = close
          ? const Color(0xFFE81123)
          : (cx.isDark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.black.withValues(alpha: 0.05));
      final fg = close && hover ? Colors.white : (hover ? cx.text1 : cx.text3);
      return AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: 46,
        height: 32,
        decoration: BoxDecoration(
          color: hover ? hoverBg : hoverBg.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Center(
          child: Icon(icon, size: size, color: fg),
        ),
      );
    },
  );
}

class _LinuxCaptionButton extends StatelessWidget {
  const _LinuxCaptionButton({
    required this.icon,
    required this.size,
    required this.onTap,
    this.close = false,
  });

  final IconData icon;
  final double size;
  final VoidCallback onTap;
  final bool close;

  @override
  Widget build(BuildContext context) => HoverRegion(
    onTap: onTap,
    builder: (context, hover) {
      final cx = context.cx;
      final fg = close && hover ? cx.bad : (hover ? cx.text1 : cx.text3);
      return AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          color: cx.glassSubtle,
          shape: BoxShape.circle,
        ),
        child: Center(
          child: Icon(icon, size: size, color: fg),
        ),
      );
    },
  );
}
