class DesktopSingleInstance {
  static Future<bool> acquirePrimary() async => true;
  static Future<void> startServer(Future<void> Function() onActivate) async {}
  static Future<bool> activateExisting() async => false;
  static Future<void> dispose() async {}
  static Future<void> exitApp(int code) async {}
}
