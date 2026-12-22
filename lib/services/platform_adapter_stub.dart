class PlatformAdapter {
  static String? dataDirOverride;
  static Future<List<String>> Function()? lanIPv4sOverride;

  static bool get elevatedUsesSameHome => false;

  static Future<String?> findCoreBinary() async => null;

  static Future<List<String>> lanIPv4s() async => [];

  static Future<int> pickFreePort({
    bool udp = false,
    int? preferred,
    Iterable<int> fallbacks = const [],
    int? excluding,
    String host = '127.0.0.1',
  }) => throw UnsupportedError('Web 端不分配本地端口');

  static Future<String> appDataDir() async => '';

  static Future<void> ensureDir(String path) async {}

  static Future<void> writeText(String path, String content) async {}

  static Future<String?> readText(String path) async => null;

  static Future<void> setSystemProxy({
    required bool enable,
    required String host,
    required int port,
    bool fast = false,
  }) async {
    throw Exception('当前平台不支持设置系统代理');
  }

  static Future<void> launchCore({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
    required bool elevated,
    required void Function() onExit,
    String seedHome = '',
  }) async {
    throw Exception('当前平台不支持内置内核');
  }

  static Future<void> stopCore({
    required String controller,
    required String secret,
    bool fast = false,
  }) async {}

  static String? coreStartupError(String controller) => null;

  static int? coreExitCode(String controller) => null;

  static Future<bool> coreExited(String controller) =>
      throw UnsupportedError('Web 端不管理本地内核进程');

  static int? corePid(String controller) => null;

  static void disposeAll() {}

  static void forceExit() {}
}
