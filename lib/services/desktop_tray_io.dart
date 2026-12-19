import 'dart:async';
import 'dart:io';

import 'package:tray_manager/tray_manager.dart';

class DesktopTrayService {
  DesktopTrayService._();

  final _TrayListener _listener = _TrayListener();
  static DesktopTrayService? _current;

  static bool get _isDesktop =>
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static Future<DesktopTrayService?> init({
    required Future<void> Function() onShow,
    required Future<void> Function() onQuit,
  }) async {
    if (!_isDesktop) return null;
    DesktopTrayService? service;
    try {
      service = DesktopTrayService._();
      service._listener.onShow = onShow;
      final tray = TrayManager.instance;
      tray.addListener(service._listener);
      final icon = Platform.isWindows
          ? 'assets/icon/tray_icon.ico'
          : 'assets/icon/tray_icon.png';
      await tray.setIcon(icon, isTemplate: false);
      await tray.setToolTip('Clash-X');
      await tray.setContextMenu(
        Menu(
          items: [
            MenuItem(
              key: 'show',
              label: '显示主窗口',
              onClick: (_) => unawaited(onShow()),
            ),
            MenuItem.separator(),
            MenuItem(
              key: 'quit',
              label: '退出 Clash-X',
              onClick: (_) => unawaited(onQuit()),
            ),
          ],
        ),
      );
      _current = service;
      return service;
    } catch (_) {
      if (service != null) {
        try {
          TrayManager.instance.removeListener(service._listener);
        } catch (_) {}
      }
      return null;
    }
  }

  Future<void> destroy() async {
    if (_current == null) return;
    _current = null;
    try {
      TrayManager.instance.removeListener(_listener);
    } catch (_) {}
    try {
      await TrayManager.instance.destroy();
    } catch (_) {}
  }
}

class _TrayListener with TrayListener {
  Future<void> Function()? onShow;

  @override
  void onTrayIconMouseDown() {
    unawaited(onShow?.call());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(TrayManager.instance.popUpContextMenu());
  }
}
