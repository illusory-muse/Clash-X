import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'services/desktop_single_instance.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final isDesktopNative = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);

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
    const options = WindowOptions(
      size: Size(1040, 720),
      minimumSize: Size(860, 580),
      center: true,
      title: 'Clash-X',
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: false,
      backgroundColor: Color(0xFFEEF4FF),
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
        await DesktopSingleInstance.startServer(() async {
          try {
            await windowManager.show();
            await windowManager.restore();
            await windowManager.focus();
          } catch (_) {}
        });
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

  runApp(const CxApp());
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
                  'Clash-X 已在运行',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  '暂时无法唤醒主窗口。请稍后重试，或在任务管理器中结束旧的 Clash-X 进程后再打开。',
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
