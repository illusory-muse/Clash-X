import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'windows/tray_icon.dart';

class DesktopTrayService with TrayListener {
  DesktopTrayService._(this._onShow);

  final Future<void> Function() _onShow;
  bool _disposed = false;

  static Future<DesktopTrayService?> init({
    required Future<void> Function() onShow,
    required Future<void> Function() onQuit,
  }) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return null;
    final service = DesktopTrayService._(onShow);
    final tray = TrayManager.instance;
    tray.addListener(service);
    try {
      await tray.setIcon(
        Platform.isWindows
            ? 'assets/icon/tray_icon.ico'
            : 'assets/icon/tray_icon.png',
      );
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
    } catch (error) {
      debugPrint('托盘初始化失败：$error');
      await service.destroy();
      return null;
    }
    // The Linux AppIndicator plugin has no setToolTip method.
    if (!Platform.isLinux) {
      try {
        await tray.setToolTip('Clash-X');
      } catch (error) {
        debugPrint('无法设置托盘提示：$error');
      }
    }
    return service;
  }

  Future<bool> canHide() async {
    if (Platform.isWindows) {
      return hasWindowsTrayIcon(await windowManager.getId());
    }
    if (Platform.isMacOS) return await TrayManager.instance.getBounds() != null;
    final client = DBusClient.session();
    try {
      const watcher = 'org.kde.StatusNotifierWatcher';
      if (!await client.nameHasOwner(watcher)) return false;
      final host = DBusRemoteObject(
        client,
        name: watcher,
        path: DBusObjectPath('/StatusNotifierWatcher'),
      );
      final registered = await host.getProperty(
        watcher,
        'IsStatusNotifierHostRegistered',
        signature: DBusSignature('b'),
      );
      return registered.asBoolean();
    } finally {
      await client.close();
    }
  }

  Future<void> destroy() async {
    if (_disposed) return;
    _disposed = true;
    final tray = TrayManager.instance;
    tray.removeListener(this);
    try {
      await tray.destroy();
    } catch (error) {
      debugPrint('无法移除托盘图标：$error');
    }
  }

  @override
  void onTrayIconMouseDown() => unawaited(_onShow());

  @override
  void onTrayIconRightMouseDown() {
    unawaited(TrayManager.instance.popUpContextMenu());
  }
}
