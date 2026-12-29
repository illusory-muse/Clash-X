import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import 'models/models.dart' show AppSettings;
import 'services/desktop_single_instance.dart';
import 'services/desktop_tray.dart';
import 'services/platform_adapter.dart';
import 'state/app_controller.dart';
import 'theme/cx_theme.dart';
import 'ui/shells/adaptive_shell.dart';
import 'ui/app_scope.dart';
import 'ui/widgets/common.dart';
import 'ui/widgets/startup_screen.dart';

export 'ui/shells/adaptive_shell.dart' show AdaptiveShell;

bool get isDesktopNative =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows);

Future<void> showDesktopWindow() async {
  try {
    await windowManager.show();
    await windowManager.focus();
  } catch (_) {}
}

class CxApp extends StatefulWidget {
  const CxApp({
    super.key,
    this.createController = AppController.new,
    this.initTray = DesktopTrayService.init,
  });

  final AppController Function() createController;
  final Future<DesktopTrayService?> Function({
    required Future<void> Function() onShow,
    required Future<void> Function() onQuit,
  })
  initTray;

  @override
  State<CxApp> createState() => _CxAppState();
}

class _CxAppState extends State<CxApp> with WindowListener {
  late final AppController _controller = widget.createController();
  final ValueNotifier<bool> _dark = ValueNotifier<bool>(false);
  bool _windowHookInstalled = false;
  Future<bool>? _exit;
  bool get _quitting => _exit != null;
  bool _inputLocked = false;
  Future<DesktopTrayService?>? _tray;
  Future<void>? _hiding;
  Timer? _windowSizeTimer;
  int _windowSizeRequest = 0;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<bool>? _visibility;

  void _syncTheme() {
    final dark = _controller.settings.darkMode;
    if (_dark.value != dark) _dark.value = dark;
  }

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      // Tab visibility, not window focus, owns the browser's polling lifetime.
      _visibility = PlatformAdapter.watchPageVisibility(
        _controller.setForeground,
      );
    } else {
      _lifecycle = AppLifecycleListener(
        onResume: _windowVisible,
        onShow: _windowVisible,
        onHide: () => _controller.setForeground(false),
        onPause: () => _controller.setForeground(false),
        onExitRequested: isDesktopNative ? _onExitRequested : null,
      );
    }
    _controller.addListener(_syncTheme);
    unawaited(
      _controller.initialize().then((_) async {
        if (!mounted || _quitting) return;
        _syncTheme();
        await _restoreWindowSize();
      }),
    );
    if (isDesktopNative) {
      _windowHookInstalled = true;
      unawaited(windowManager.setPreventClose(true));
      windowManager.addListener(this);
      _tray = widget.initTray(onShow: showDesktopWindow, onQuit: _quitApp);
    }
  }

  Future<void> _destroyTray() async {
    final pending = _tray;
    _tray = null;
    final service = await pending;
    await service?.destroy();
  }

  Future<void> _restoreWindowSize() async {
    if (!isDesktopNative) return;
    final w = _controller.settings.windowWidth.clamp(
      AppSettings.minWindowWidth,
      4096,
    );
    final h = _controller.settings.windowHeight.clamp(
      AppSettings.minWindowHeight,
      3000,
    );
    try {
      final current = await windowManager.getSize();
      if ((current.width - w).abs() > 1 || (current.height - h).abs() > 1) {
        await windowManager.setSize(Size(w.toDouble(), h.toDouble()));
      }
    } catch (_) {}
  }

  void _scheduleWindowSizeSave() {
    if (!isDesktopNative || _quitting) return;
    _windowSizeTimer?.cancel();
    _windowSizeTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(_persistWindowSize());
    });
  }

  Future<void> _persistWindowSize() async {
    final request = ++_windowSizeRequest;
    try {
      final size = await windowManager.getSize();
      if (!mounted || request != _windowSizeRequest) return;
      await _controller.saveWindowSize(size.width, size.height);
    } catch (_) {}
  }

  @override
  void onWindowResize() => _scheduleWindowSizeSave();

  @override
  void onWindowResized() => _scheduleWindowSizeSave();

  @override
  void onWindowMinimize() => _controller.setForeground(false);

  void _windowVisible() => _controller.setForeground(true);

  @override
  void onWindowRestore() => _windowVisible();

  @override
  void onWindowFocus() => _windowVisible();

  @override
  void onWindowClose() => unawaited(_closeWindow());

  Future<AppExitResponse> _onExitRequested() async {
    // Flutter can consume WM_CLOSE / delete-event before window_manager.
    // On macOS this callback is application termination (e.g. Cmd+Q).
    if (defaultTargetPlatform != TargetPlatform.macOS && !_quitting) {
      await _closeWindow();
      return AppExitResponse.cancel;
    }
    return await _prepareExit() ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  Future<void> _closeWindow() =>
      _hiding ??= _hideToTray().whenComplete(() => _hiding = null);

  Future<void> _hideToTray() async {
    if (_quitting) return;
    try {
      final tray = await _tray?.timeout(const Duration(seconds: 2));
      if (!mounted || _quitting || !await windowManager.isVisible()) return;
      if (tray != null &&
          await tray.canHide().timeout(const Duration(seconds: 1))) {
        if (!mounted || _quitting) return;
        await windowManager.hide();
        _controller.setForeground(false);
        return;
      }
    } catch (error) {
      debugPrint('无法隐藏到托盘：$error');
    }
    if (!mounted || _quitting) return;
    try {
      await windowManager.minimize();
    } catch (error) {
      _controller.showToast('无法最小化窗口：$error');
    }
  }

  Future<bool> _prepareExit() =>
      _exit ??= _controller.prepareDesktopExit(_cleanup).then((ok) {
        if (!ok) _exit = null;
        return ok;
      });

  Future<bool> _cleanup() async {
    if (!_controller.hasProtectedDraft) {
      _windowSizeTimer?.cancel();
      await _persistWindowSize()
          .then((_) => _controller.pendingSettings)
          .timeout(
            const Duration(milliseconds: 120),
            onTimeout: () {
              // Don't start a late write after shutdown has begun.
              _windowSizeRequest++;
            },
          );
    }
    // The editor can still accept input while the window size is flushing.
    if (_controller.hasProtectedDraft) {
      await showDesktopWindow();
      _controller.showToast('请先完成保存或关闭配置编辑器');
      return false;
    }
    // No more edits can be saved once desktop proxy/core teardown starts.
    if (!mounted) return false;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _inputLocked = true);
    try {
      await _controller.shutdown(fast: true);
    } catch (error) {
      if (mounted) setState(() => _inputLocked = false);
      await showDesktopWindow();
      _controller.showToast('退出已取消，请重试：$error');
      return false;
    }
    try {
      await _destroyTray().timeout(const Duration(milliseconds: 250));
    } catch (_) {}
    try {
      await windowManager
          .setPreventClose(false)
          .timeout(const Duration(milliseconds: 120));
    } catch (_) {}
    // Never await cleanup before exit: releasing the Windows single-instance
    // file lock can block indefinitely and keep the process alive. The OS
    // releases the lock/handle when the process exits.
    unawaited(DesktopSingleInstance.dispose());
    return true;
  }

  Future<void> _quitApp() async {
    if (_quitting || !await _prepareExit()) return;
    unawaited(windowManager.destroy());
    PlatformAdapter.forceExit();
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    unawaited(_visibility?.cancel());
    _controller.removeListener(_syncTheme);
    if (_windowHookInstalled) {
      windowManager.removeListener(this);
    }
    _windowSizeTimer?.cancel();
    unawaited(_destroyTray());
    _dark.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _dark,
      child: NotificationListener<DesktopWindowRequest>(
        onNotification: (request) {
          if (!isDesktopNative) return false;
          if (request.quit) {
            unawaited(_quitApp());
          } else {
            onWindowClose();
          }
          return true;
        },
        child: _AppHome(controller: _controller),
      ),
      builder: (context, dark, home) => ExcludeFocus(
        excluding: _inputLocked,
        child: AbsorbPointer(
          absorbing: _inputLocked,
          child: CxMaterialApp(dark: dark, home: home!),
        ),
      ),
    );
  }
}

class CxMaterialApp extends StatelessWidget {
  const CxMaterialApp({super.key, required this.dark, required this.home});

  final bool dark;
  final Widget home;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Clash-X',
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    debugShowCheckedModeBanner: false,
    theme: buildCxTheme(dark: false),
    darkTheme: buildCxTheme(dark: true),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: home,
  );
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
          final Widget page;
          if (c.showStartupScreen) {
            final loading = c.startupLoading;
            final initFailed = c.initializationError != null;
            page = KeyedSubtree(
              key: ValueKey(loading ? 'startup-loading' : 'startup-stopped'),
              child: _StartupWindowFrame(
                child: StartupScreen(
                  loading: loading,
                  onRetry: () {
                    if (initFailed) {
                      unawaited(c.initialize());
                    } else {
                      unawaited(c.reconnect());
                    }
                  },
                ),
              ),
            );
          } else {
            page = const KeyedSubtree(
              key: ValueKey('shell'),
              child: AdaptiveShell(),
            );
          }
          final content = AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              fit: StackFit.expand,
              children: [
                ...previousChildren,
                if (currentChild != null) currentChild,
              ],
            ),
            child: page,
          );
          final Widget surface;
          if (c.showStartupScreen && !c.isWeb) {
            surface = ColoredBox(
              key: const ValueKey('startup-native-background'),
              color: dark ? const Color(0xFF121722) : const Color(0xFFF8FAFD),
              child: content,
            );
          } else if (c.isWeb && !c.supportsProfiles) {
            surface = DecoratedBox(
              key: const ValueKey('startup-web-background'),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: const Alignment(-0.82, -0.57),
                  end: const Alignment(0.82, 0.57),
                  colors: dark
                      ? const [
                          Color(0xFF101A28),
                          Color(0xFF121722),
                          Color(0xFF161529),
                        ]
                      : const [
                          Color(0xFFE2F4FF),
                          Color(0xFFF1F6FE),
                          Color(0xFFE8F8F0),
                          Color(0xFFECE9FF),
                        ],
                  stops: dark ? const [0, 0.5, 1] : const [0, 0.42, 0.72, 1],
                ),
              ),
              child: content,
            );
          } else {
            surface = MeshBackground(dark: dark, child: content);
          }
          return Material(
            type: MaterialType.transparency,
            child: ToastHost(
              controller: controller,
              enabled:
                  !c.showStartupScreen && !(c.isWeb && !c.supportsProfiles),
              child: surface,
            ),
          );
        },
      ),
    );
  }
}

class _StartupWindowFrame extends StatelessWidget {
  const _StartupWindowFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    if (!c.isDesktopNative || kIsWeb) return child;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final linux = defaultTargetPlatform == TargetPlatform.linux;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: mac ? 40 : (linux ? 36 : 32),
          child: Row(
            children: [
              if (mac)
                const Padding(
                  padding: EdgeInsets.only(left: 14, top: 12),
                  child: Row(
                    spacing: 8,
                    children: [
                      _StartupWindowButton(
                        _StartupWindowAction.close,
                        mac: true,
                        linux: false,
                      ),
                      _StartupWindowButton(
                        _StartupWindowAction.minimize,
                        mac: true,
                        linux: false,
                      ),
                      _StartupWindowButton(
                        _StartupWindowAction.maximize,
                        mac: true,
                        linux: false,
                      ),
                    ],
                  ),
                ),
              const Expanded(
                child: _StartupDragArea(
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
                      _StartupWindowButton(
                        _StartupWindowAction.minimize,
                        mac: false,
                        linux: linux,
                      ),
                      _StartupWindowButton(
                        _StartupWindowAction.maximize,
                        mac: false,
                        linux: linux,
                      ),
                      _StartupWindowButton(
                        _StartupWindowAction.close,
                        mac: false,
                        linux: linux,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

Future<void> _toggleStartupMaximize() async {
  if (await windowManager.isMaximized()) {
    await windowManager.unmaximize();
  } else {
    await windowManager.maximize();
  }
}

class _StartupDragArea extends StatelessWidget {
  const _StartupDragArea({required this.child, this.doubleTapMaximize = false});

  final Widget child;
  final bool doubleTapMaximize;

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    if (!c.isDesktopNative || kIsWeb) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => unawaited(windowManager.startDragging()),
      onDoubleTap: doubleTapMaximize ? _toggleStartupMaximize : null,
      child: child,
    );
  }
}

enum _StartupWindowAction {
  close('关闭', LucideIcons.x, Color(0xFFFF5F57)),
  minimize('最小化', LucideIcons.minus, Color(0xFFFEBC2E)),
  maximize('最大化 / 还原', LucideIcons.square, Color(0xFF28C840));

  const _StartupWindowAction(this.label, this.icon, this.dotColor);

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
        unawaited(_toggleStartupMaximize());
    }
  }
}

class _StartupWindowButton extends StatelessWidget {
  const _StartupWindowButton(
    this.action, {
    required this.mac,
    required this.linux,
  });

  final _StartupWindowAction action;
  final bool mac;
  final bool linux;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: action.label,
    child: HoverRegion(
      onTap: () => action.invoke(context),
      builder: (context, hover) =>
          mac ? _trafficLight(hover) : _captionButton(context, hover),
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
            action == _StartupWindowAction.maximize
                ? LucideIcons.plus
                : action.icon,
            size: 6,
            color: Colors.black.withValues(alpha: 0.55),
          )
        : null,
  );

  Widget _captionButton(BuildContext context, bool hover) {
    final cx = context.cx;
    final close = action == _StartupWindowAction.close;
    final maximize = action == _StartupWindowAction.maximize;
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
