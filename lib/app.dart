import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'services/desktop_single_instance.dart';
import 'services/desktop_tray.dart';
import 'services/platform_adapter.dart';
import 'state/app_controller.dart';
import 'theme/cx_theme.dart';
import 'ui/shells/desktop_shell.dart';
import 'ui/shells/mobile_shell.dart';
import 'ui/shells/web_shell.dart';
import 'ui/views/control_view.dart' show AppScope;
import 'ui/widgets/command_palette.dart';
import 'ui/widgets/common.dart';

class CxApp extends StatefulWidget {
  const CxApp({super.key});

  @override
  State<CxApp> createState() => _CxAppState();
}

class _CxAppState extends State<CxApp> with WindowListener {
  final AppController _controller = AppController();
  final ValueNotifier<bool> _dark = ValueNotifier<bool>(false);
  bool _windowHookInstalled = false;
  bool _closing = false;
  bool _quitting = false;
  DesktopTrayService? _tray;
  Timer? _windowSizeTimer;

  bool get _isDesktopNative =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);

  @override
  void initState() {
    super.initState();
    _controller.addListener(_syncTheme);
    unawaited(
      _controller.initialize().then((_) async {
        if (!mounted || _quitting) return;
        _syncTheme();
        await _restoreWindowSize();
      }),
    );
    if (_isDesktopNative) {
      _windowHookInstalled = true;
      unawaited(windowManager.setPreventClose(true));
      windowManager.addListener(this);
      unawaited(_initTray());
    }
  }

  Future<void> _initTray() async {
    final tray = await DesktopTrayService.init(
      onShow: _showWindow,
      onQuit: _quitApp,
    );
    if (!mounted) {
      await tray?.destroy();
      return;
    }
    _tray = tray;
  }

  Future<void> _restoreWindowSize() async {
    if (!_isDesktopNative) return;
    final w = _controller.settings.windowWidth.clamp(860, 4096);
    final h = _controller.settings.windowHeight.clamp(580, 3000);
    try {
      final current = await windowManager.getSize();
      if ((current.width - w).abs() > 1 || (current.height - h).abs() > 1) {
        await windowManager.setSize(Size(w.toDouble(), h.toDouble()));
      }
    } catch (_) {}
  }

  void _scheduleWindowSizeSave() {
    if (!_isDesktopNative || _quitting) return;
    _windowSizeTimer?.cancel();
    _windowSizeTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(_persistWindowSize());
    });
  }

  Future<void> _persistWindowSize() async {
    try {
      final size = await windowManager.getSize();
      await _controller.saveWindowSize(size.width, size.height);
    } catch (_) {}
  }

  @override
  void onWindowResize() => _scheduleWindowSizeSave();

  @override
  void onWindowResized() => _scheduleWindowSizeSave();

  Future<void> _showWindow() async {
    try {
      await windowManager.show();
      await windowManager.restore();
      await windowManager.focus();
    } catch (_) {}
  }

  void _syncTheme() {
    final dark = _controller.settings.darkMode;
    if (_dark.value != dark) _dark.value = dark;
  }

  @override
  void onWindowClose() {
    if (_quitting) return;
    if (_tray != null) {
      unawaited(_hideToTray());
      return;
    }
    unawaited(_quitApp());
  }

  Future<void> _hideToTray() async {
    try {
      await windowManager.hide();
    } catch (_) {}
  }

  Future<void> _quitApp() async {
    if (_closing) return;
    _closing = true;
    _quitting = true;
    _windowSizeTimer?.cancel();
    unawaited(_persistWindowSize());
    try {
      await _tray?.destroy().timeout(const Duration(milliseconds: 250));
    } catch (_) {}
    final budget = defaultTargetPlatform == TargetPlatform.macOS
        ? const Duration(seconds: 25)
        : const Duration(milliseconds: 1200);
    try {
      await _controller.shutdown(fast: true).timeout(budget);
    } catch (_) {
      // Never block exiting on core/proxy cleanup.
    }
    PlatformAdapter.disposeAll();
    try {
      await windowManager.setPreventClose(false).timeout(
        const Duration(milliseconds: 120),
      );
    } catch (_) {}
    unawaited(windowManager.destroy());
    // Never await cleanup before exit: releasing the Windows single-instance
    // file lock can block indefinitely and keep the process alive. The OS
    // releases the lock/handle when the process exits.
    unawaited(DesktopSingleInstance.dispose());
    PlatformAdapter.forceExit();
  }

  @override
  void dispose() {
    _controller.removeListener(_syncTheme);
    if (_windowHookInstalled) {
      windowManager.removeListener(this);
    }
    _windowSizeTimer?.cancel();
    unawaited(_tray?.destroy());
    _dark.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _dark,
      builder: (context, dark, _) {
        return MaterialApp(
          title: 'Clash-X',
          debugShowCheckedModeBanner: false,
          theme: buildCxTheme(dark: false),
          darkTheme: buildCxTheme(dark: true),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: _AppHome(controller: _controller),
        );
      },
    );
  }
}

class _AppHome extends StatelessWidget {
  const _AppHome({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: controller,
      child: Builder(
        builder: (context) {
          final c = AppScope.of(context);
          final dark = Theme.of(context).brightness == Brightness.dark;
          return Material(
            type: MaterialType.transparency,
            child: ToastHost(
              controller: controller,
              child: MeshBackground(
                dark: dark,
                child: c.loaded
                    ? const _AdaptiveShell()
                    : const _LoadingScreen(),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();

  @override
  Widget build(BuildContext context) {
    final cx = context.cx;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cx.accent,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: cx.accentGlow,
                  blurRadius: 20,
                  spreadRadius: -4,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Text(
              'X',
              style: context.text(
                size: 20,
                weight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Clash-X',
            style: context.text(size: 15, weight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            '正在准备 Mihomo 内核...',
            style: context.text(size: 11, color: cx.text3),
          ),
        ],
      ),
    );
  }
}

class _AdaptiveShell extends StatefulWidget {
  const _AdaptiveShell();

  @override
  State<_AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<_AdaptiveShell> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'cx-shortcuts');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _openCommandPalette(
    BuildContext context,
    AppController c,
  ) async {
    await showGlassDialog<void>(
      context: context,
      maxWidth: 460,
      builder: (_) => CommandPaletteDialog(controller: c, hostContext: context),
    );
    if (mounted) _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    final Widget shell;
    if (kIsWeb) {
      switch (c.previewShell) {
        case 'mobile':
          shell = MobileShell(controller: c);
        case 'macos':
          shell = DesktopShell(controller: c, style: DesktopStyle.macos);
        case 'windows':
          shell = DesktopShell(controller: c, style: DesktopStyle.windows);
        case 'linux':
          shell = DesktopShell(controller: c, style: DesktopStyle.linux);
        default:
          shell = WebShell(
            controller: c,
            onOpenCommandPalette: () => _openCommandPalette(context, c),
          );
      }
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      shell = MobileShell(controller: c);
    } else {
      shell = DesktopShell(
        controller: c,
        style: DesktopShell.styleForPlatform(),
      );
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            _openCommandPalette(context, c),
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
            _openCommandPalette(context, c),
      },
      child: Focus(focusNode: _focusNode, autofocus: true, child: shell),
    );
  }
}
