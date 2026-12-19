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
      await DesktopSingleInstance.activateExisting();
      await DesktopSingleInstance.exitApp(0);
      return;
    }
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
    await windowManager.waitUntilReadyToShow(options, () async {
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
    });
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
