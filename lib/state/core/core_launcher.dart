import 'dart:math';

import 'package:path/path.dart' as p;

import '../../domain/runtime_config.dart';
import '../../models/models.dart';
import '../../services/android_vpn.dart';
import '../../services/mihomo_api.dart';
import '../../services/platform_adapter.dart';
import 'android_core_session.dart';
import 'core_session.dart';
import 'desktop_core_session.dart';

/// Prepares files and ports only. The lifecycle takes ownership before start().
class CoreLauncher {
  const CoreLauncher();

  Future<CoreSession> prepare({
    required CoreTarget target,
    required AppSettings settings,
    required Profile? profile,
    required bool elevated,
  }) async {
    if (target == CoreTarget.web) {
      return WebCoreSession(
        MihomoApi(baseUrl: '${Uri.base.origin}/api', secret: ''),
      );
    }
    final android = target == CoreTarget.android;
    final data = await PlatformAdapter.appDataDir();
    final regularHome = p.join(data, 'core');
    final separate = elevated && !PlatformAdapter.elevatedUsesSameHome;
    final home = separate ? p.join(data, 'core-elevated') : regularHome;
    final path = separate
        ? p.join(data, 'runtime-elevated.yaml')
        : p.join(home, 'runtime.yaml');
    await PlatformAdapter.ensureDir(home);

    // A recreated Android activity may still have a service on our mixed port.
    final existing = android ? await AndroidVpnBridge.getState() : null;
    final usePreferredPort =
        existing?.running == true ||
        await PlatformAdapter.isPortFree(settings.mixedPort);
    final mixedPort = usePreferredPort ? settings.mixedPort : await _freePort();
    final port = await _freePort(excluding: mixedPort);
    final yaml = buildRuntimeConfig(
      profile: profile,
      settings: settings,
      isAndroid: android,
      mixedPort: mixedPort,
    );
    await PlatformAdapter.writeText(path, yaml);
    final random = Random.secure();
    final secret = List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final api = MihomoApi(baseUrl: 'http://127.0.0.1:$port', secret: secret);
    if (android) {
      return AndroidCoreSession(
        api,
        mixedPort: mixedPort,
        homeDir: home,
        runtimePath: path,
        settings: settings,
      );
    }
    return DesktopCoreSession(
      api,
      mixedPort: mixedPort,
      home: home,
      runtimePath: path,
      seedHome: separate ? regularHome : '',
      elevated: elevated,
    );
  }

  Future<int> _freePort({int? excluding}) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final port = await PlatformAdapter.pickFreePort();
      if (port > 0 && port != excluding) return port;
    }
    throw CoreException('无法分配本地端口');
  }
}
