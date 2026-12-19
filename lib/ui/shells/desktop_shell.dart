import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_controller.dart';
import '../../theme/cx_theme.dart';
import '../views/connections_view.dart';
import '../views/control_view.dart';
import '../views/logs_view.dart';
import '../views/profiles/profile_editor_view.dart';
import '../views/profiles_view.dart';
import '../views/proxies_view.dart';
import '../widgets/common.dart';

enum DesktopStyle { macos, windows, linux }

class DesktopShell extends StatelessWidget {
  const DesktopShell({
    super.key,
    required this.controller,
    required this.style,
  });

  final AppController controller;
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
    return Row(
      children: [
        SizedBox(
          width: sidebarWidth,
          child: GlassBlur(
            color: context.cx.glassSidebar,
            blur: 32,
            child: _Sidebar(style: style, controller: c),
          ),
        ),
        Container(width: 1, color: context.cx.borderSoft),
        Expanded(
          child: GlassBlur(
            color: context.cx.glassContent,
            blur: 22,
            child: _ContentArea(style: style, controller: c),
          ),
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
    final versionLabel = c.coreVersion.isEmpty
        ? 'mihomo'
        : (c.coreVersion.startsWith('v') ? c.coreVersion : 'v${c.coreVersion}');

    return Column(
      children: [
        if (style == DesktopStyle.macos)
          _MacTrafficLights()
        else if (style == DesktopStyle.windows)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 12),
            child: _DragArea(
              child: Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cx.accent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'X',
                  style: context.text(
                    size: 12,
                    weight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 12),
            child: _DragArea(
              child: Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cx.accent,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  'X',
                  style: context.text(
                    size: 12,
                    weight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: style == DesktopStyle.windows ? 6 : 8,
            ),
            child: Column(
              children: [
                _RailItem(
                  icon: cxIconControl,
                  label: '控制',
                  active: c.activeTab == 'control',
                  style: style,
                  onTap: () => c.setTab('control'),
                ),
                const SizedBox(height: 6),
                _RailItem(
                  icon: cxIconProxies,
                  label: '节点',
                  active: c.activeTab == 'proxies',
                  style: style,
                  onTap: () => c.setTab('proxies'),
                ),
                const SizedBox(height: 6),
                _RailItem(
                  icon: cxIconProfiles,
                  label: '配置',
                  active: c.activeTab == 'profiles',
                  style: style,
                  onTap: () => c.setTab('profiles'),
                ),
                const SizedBox(height: 6),
                _RailItem(
                  icon: cxIconConnections,
                  label: '连接',
                  active: c.activeTab == 'connections',
                  style: style,
                  onTap: () => c.setTab('connections'),
                ),
                const SizedBox(height: 6),
                _RailItem(
                  icon: cxIconLogs,
                  label: '日志',
                  active: c.activeTab == 'logs',
                  style: style,
                  onTap: () => c.setTab('logs'),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 4),
          child: Tooltip(
            message: c.settings.darkMode ? '切换为浅色外观' : '切换为深色外观',
            child: SoftIconButton(
              icon: c.settings.darkMode ? LucideIcons.sun : LucideIcons.moon,
              size: 28,
              iconSize: 14,
              bg: Colors.transparent,
              onTap: c.toggleTheme,
            ),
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
              style: context.text(size: 10, color: cx.text3, mono: true),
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
      doubleTapMaximize: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 18),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _TrafficDot(
              color: const Color(0xFFFF5F57),
              icon: LucideIcons.x,
              tooltip: '关闭',
              onTap: () => windowManager.close(),
            ),
            const SizedBox(width: 7),
            _TrafficDot(
              color: const Color(0xFFFEBC2E),
              icon: LucideIcons.minus,
              tooltip: '最小化',
              onTap: () => windowManager.minimize(),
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

class _TrafficDot extends StatefulWidget {
  const _TrafficDot({
    required this.color,
    required this.icon,
    required this.onTap,
    this.tooltip,
  });

  final Color color;
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  State<_TrafficDot> createState() => _TrafficDotState();
}

class _TrafficDotState extends State<_TrafficDot> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final dot = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: _hover ? widget.color : widget.color.withValues(alpha: 0.95),
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.black.withValues(alpha: 0.08),
              width: 0.5,
            ),
          ),
          child: _hover
              ? Icon(
                  widget.icon,
                  size: 6,
                  color: Colors.black.withValues(alpha: 0.55),
                )
              : null,
        ),
      ),
    );
    return widget.tooltip == null
        ? dot
        : Tooltip(message: widget.tooltip!, child: dot);
  }
}

class _DragArea extends StatelessWidget {
  const _DragArea({required this.child, this.doubleTapMaximize = false});

  final Widget child;
  final bool doubleTapMaximize;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      onDoubleTap: doubleTapMaximize ? _toggleMaximize : null,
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

class _RailItem extends StatefulWidget {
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
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final active = widget.active;
    final windows = widget.style == DesktopStyle.windows;
    final Color bg;
    final Color fg;
    if (windows) {
      bg = active || _hover
          ? cx.glassSubtle
          : cx.glassSubtle.withValues(alpha: 0);
      fg = active ? cx.text1 : (_hover ? cx.text1 : cx.text2);
    } else {
      bg = active
          ? cx.accentSoft
          : (_hover
              ? cx.glassSubtle
              : cx.accentSoft.withValues(alpha: 0));
      fg = active ? cx.accent : (_hover ? cx.text1 : cx.text2);
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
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
                  Icon(widget.icon, size: 16, color: fg),
                  const SizedBox(height: 4),
                  Text(
                    widget.label,
                    style: context.text(
                      size: 10,
                      weight: active ? FontWeight.w600 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContentArea extends StatelessWidget {
  const _ContentArea({required this.style, required this.controller});

  final DesktopStyle style;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final view = _view(c);
    final editingId = c.editingProfileId;
    final editing =
        c.activeTab == 'profiles' &&
        editingId != null &&
        c.profiles.isNotEmpty;
    final pageKey = editing
        ? 'editor:$editingId:${c.editingOverride}'
        : c.activeTab;
    final order = editing ? 100 : (_tabOrder[c.activeTab] ?? 0);
    final animatedView = CxPageSwitcher(
      pageKey: pageKey,
      order: order,
      child: view,
    );
    if (style == DesktopStyle.macos) {
      return Stack(
        children: [
          Positioned.fill(child: animatedView),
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
      return Column(
        children: [
          SizedBox(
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
                  onTap: () => windowManager.minimize(),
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
                  onTap: () => windowManager.close(),
                ),
              ],
            ),
          ),
          Expanded(child: animatedView),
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
                      onTap: () => windowManager.minimize(),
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
                      onTap: () => windowManager.close(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(child: animatedView),
      ],
    );
  }

  static const _tabOrder = {
    'control': 0,
    'proxies': 1,
    'profiles': 2,
    'connections': 3,
    'logs': 4,
  };

  Widget _view(AppController c) {
    final editingId = c.editingProfileId;
    if (c.activeTab == 'profiles' &&
        editingId != null &&
        c.profiles.isNotEmpty) {
      final profile = c.profiles.firstWhere(
        (p) => p.id == editingId,
        orElse: () => c.profiles.first,
      );
      return ProfileEditorView(
        key: ValueKey('${profile.id}_${c.editingOverride}'),
        controller: c,
        profile: profile,
        isOverride: c.editingOverride,
        isMobile: false,
      );
    }
    return switch (c.activeTab) {
      'proxies' => ProxiesView(isMobile: false),
      'profiles' => ProfilesView(isMobile: false),
      'connections' => ConnectionsView(isMobile: false),
      'logs' => LogsView(isMobile: false),
      _ => ControlView(controller: c, isMobile: false),
    };
  }

}

class _WinCaptionButton extends StatefulWidget {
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
  State<_WinCaptionButton> createState() => _WinCaptionButtonState();
}

class _WinCaptionButtonState extends State<_WinCaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final hoverBg = widget.close
        ? const Color(0xFFE81123)
        : (cx.isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.05));
    final fg = widget.close && _hover
        ? Colors.white
        : (_hover ? cx.text1 : cx.text3);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 46,
          height: 32,
          decoration: BoxDecoration(
            color: _hover ? hoverBg : hoverBg.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Center(
            child: Icon(widget.icon, size: widget.size, color: fg),
          ),
        ),
      ),
    );
  }
}

class _LinuxCaptionButton extends StatefulWidget {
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
  State<_LinuxCaptionButton> createState() => _LinuxCaptionButtonState();
}

class _LinuxCaptionButtonState extends State<_LinuxCaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    final fg = widget.close && _hover ? cx.bad : (_hover ? cx.text1 : cx.text3);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            color: cx.glassSubtle,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Icon(widget.icon, size: widget.size, color: fg),
          ),
        ),
      ),
    );
  }
}
