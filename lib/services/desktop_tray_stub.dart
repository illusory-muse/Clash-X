class DesktopTrayService {
  static Future<DesktopTrayService?> init({
    required Future<void> Function() onShow,
    required Future<void> Function() onQuit,
  }) async => null;

  Future<bool> canHide() async => false;
  Future<void> destroy() async {}
}
