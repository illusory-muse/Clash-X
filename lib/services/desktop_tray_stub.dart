class DesktopTrayService {
  static Future<DesktopTrayService?> init({
    required Future<void> Function() onShow,
    required Future<void> Function() onQuit,
  }) async => null;

  Future<void> destroy() async {}
}
