import 'dart:typed_data';

import 'platform_types.dart';

class PlatformAdapter {
  static String? dataDirOverride;
  static void Function(String controller)? onCoreExit;

  static bool get supportsLocalCore => false;

  static bool get elevatedUsesSameHome => false;

  static Future<String?> findCoreBinary() async => null;

  static Future<List<String>> lanIPv4s() async => [];

  static Future<int> pickFreePort() async => 0;

  static Future<bool> isPortFree(int port) async => true;

  static Future<String> appDataDir() async => '';

  static Future<void> ensureDir(String path) async {}

  static Future<void> writeText(String path, String content) async {}

  static Future<String?> readText(String path) async => null;

  static Future<String> readPickedFile(String? path, Uint8List? bytes) async {
    throw Exception('当前环境无法读取本地文件');
  }

  static Future<void> setSystemProxy({
    required bool enable,
    required String host,
    required int port,
    bool fast = false,
  }) async {
    throw Exception('当前平台不支持设置系统代理');
  }

  static Future<LocalCoreLaunch> launchCore({
    required String homeDir,
    required String configPath,
    required String controller,
    required String secret,
    required bool elevated,
    String seedHome = '',
  }) async {
    throw Exception('当前平台不支持内置内核');
  }

  static Future<void> stopCore({
    required String controller,
    required String secret,
    required bool elevated,
    bool fast = false,
  }) async {}

  static String? coreOutput(String controller) => null;

  static int? coreExitCode(String controller) => null;

  static int? corePid(String controller) => null;

  static void disposeAll() {}

  static void forceExit() {}
}
