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
    final native = android ? await AndroidVpnBridge.connection() : null;
    final existing = native?.connection;
    if (existing != null) {
      return AndroidCoreSession(
        MihomoApi(
          baseUrl: 'http://${existing.controller}',
          secret: existing.secret,
        ),
        mixedPort: existing.mixedPort,
        settings: settings,
        lease: native!.lease,
      );
    }
    // mixed-port belongs to Clash-X, not the profile or subscription.
    const configuredMixedPort = null;
    const preferred = defaultMixedPort;
    // Android also starts without Flutter. The engine chooses the actual port
    // for every native start; its recovery YAML stores only the requested one.
    final mixedPort = android
        ? preferred
        : await PlatformAdapter.pickFreePort(
            preferred: preferred,
            udp: true,
            host: runtimeBindHost(profile),
          );
    final port = await PlatformAdapter.pickFreePort(excluding: mixedPort);
    final yaml = buildRuntimeConfig(
      profile: profile,
      routing: (mode: settings.mode, tunEnabled: elevated),
      isAndroid: android,
      mixedPort: mixedPort,
    );
    final random = Random.secure();
    final secret = List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    MihomoApi connect() =>
        MihomoApi(baseUrl: 'http://127.0.0.1:$port', secret: secret);
    if (android) {
      return AndroidCoreSession(
        connect(),
        mixedPort: mixedPort,
        configuredMixedPort: configuredMixedPort,
        lease: native!.lease,
        initial: AndroidRuntime(yaml, profile),
        settings: settings,
      );
    }
    final data = await PlatformAdapter.appDataDir();
    final regularHome = p.join(data, 'core');
    final separate = elevated && !PlatformAdapter.elevatedUsesSameHome;
    final home = separate ? p.join(data, 'core-elevated') : regularHome;
    final path = separate
        ? p.join(data, 'runtime-elevated.yaml')
        : p.join(home, 'runtime.yaml');
    await PlatformAdapter.writeText(path, yaml);
    return DesktopCoreSession(
      connect(),
      mixedPort: mixedPort,
      configuredMixedPort: configuredMixedPort,
      home: home,
      runtimePath: path,
      seedHome: separate ? regularHome : '',
      elevated: elevated,
    );
  }
}
