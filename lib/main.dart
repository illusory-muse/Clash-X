import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'models/models.dart';
import 'services/desktop_single_instance.dart';
import 'services/key_value_store.dart';

({Size size, bool dark}) _defaultWindowState() => (
  size: Size(
    AppSettings.defaultWindowWidth.toDouble(),
    AppSettings.defaultWindowHeight.toDouble(),
  ),
  dark: false,
);

Future<({Size size, bool dark})> _loadWindowState() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(KeyValueStore.settingsKey);
    if (raw != null) {
      final settings = AppSettings.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      return (
        size: Size(
          settings.windowWidth
              .clamp(AppSettings.minWindowWidth, 4096)
              .toDouble(),
          settings.windowHeight
              .clamp(AppSettings.minWindowHeight, 3000)
              .toDouble(),
        ),
        dark: settings.darkMode,
      );
    }
  } catch (_) {}
  return _defaultWindowState();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var initialDark = false;

  if (isDesktopNative) {
    await windowManager.ensureInitialized();
    final primary = await DesktopSingleInstance.acquirePrimary();
    if (!primary) {
      if (!await DesktopSingleInstance.activateExisting()) {
        await windowManager.setTitle('Clash-X');
        runApp(const _ActivationErrorApp());
        await windowManager.show();
        await windowManager.focus();
        return;
      }
      await DesktopSingleInstance.exitApp(0);
      return;
    }
    // Protect cleanup even during the short interval before CxApp attaches
    // its window listener.
    await windowManager.setPreventClose(true);
    final windowState = await _loadWindowState();
    initialDark = windowState.dark;
    final options = WindowOptions(
      size: windowState.size,
      minimumSize: Size(
        AppSettings.minWindowWidth.toDouble(),
        AppSettings.minWindowHeight.toDouble(),
      ),
      center: true,
      title: 'Clash-X',
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: false,
      backgroundColor: windowState.dark
          ? const Color(0xFF121722)
          : const Color(0xFFF8FAFD),
      skipTaskbar: false,
    );
    final ready = Completer<void>();
    await windowManager.waitUntilReadyToShow(options, () async {
      try {
        // On Windows, TitleBarStyle.hidden keeps the native 8px resize border;
        // calling setAsFrameless() would remove WM_NCCALCSIZE's border adjustment
        // and make edge-dragging resize stop working.
        if (defaultTargetPlatform != TargetPlatform.windows) {
          await windowManager.setAsFrameless();
        }
        await windowManager.setResizable(true);
        await windowManager.setTitle('Clash-X');
        await windowManager.show();
        await windowManager.focus();
        await DesktopSingleInstance.startServer(showDesktopWindow);
      } catch (error) {
        debugPrint('窗口初始化失败：$error');
      } finally {
        if (!ready.isCompleted) ready.complete();
      }
    });
    await ready.future;
  } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
    );
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  runApp(CxApp(initialDark: initialDark));
}

class _ActivationErrorApp extends StatelessWidget {
  const _ActivationErrorApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Clash-X',
      home: Scaffold(
        backgroundColor: const Color(0xFFF5F7FB),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '无法打开 Clash-X',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  '暂时无法唤醒主窗口或访问应用数据目录。请检查目录权限，或从托盘退出旧版后重试。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: Color(0xFF5B6678),
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => DesktopSingleInstance.exitApp(0),
                  child: const Text('关闭'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
