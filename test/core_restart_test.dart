@Timeout(Duration(minutes: 2))
library;

import 'dart:io';
import 'dart:convert';

import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/starter_profile.dart';

Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
  String reason = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }
  fail('Timed out waiting for $reason');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('local core can start, stop and start again', () async {
    final bin =
        Platform.environment['CLASHX_CORE_BIN'] ??
        '${Directory.current.path}/core/bin/clashx-core';
    if (!File(bin).existsSync()) {
      markTestSkipped('core binary not built at $bin');
      return;
    }
    HttpOverrides.global = null;
    final tempDir = Directory.systemTemp.createTempSync('clashx-restart-test-');
    PlatformAdapter.dataDirOverride = tempDir.path;
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    // Keep the real core and supervisor, but do not probe external exit-IP services.
    final controller = AppController()..setForeground(false);
    addTearDown(() async {
      await controller.shutdown();
      controller.dispose();
      PlatformAdapter.disposeAll();
      PlatformAdapter.dataDirOverride = null;
      debugDefaultTargetPlatformOverride = null;
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    await controller.initialize();
    expect(controller.profiles, isEmpty);
    await waitFor(() => controller.running, reason: 'empty-config core start');
    expect(controller.coreVersion, isNotEmpty);
    expect(controller.mixedPort, greaterThan(0));

    // Adding the first profile hot-applies to the already running daemon.
    final port = controller.mixedPort;
    await controller.addLocalProfile(
      name: 'Test',
      content:
          '''
port: $port
routing-mark: 0b0
defaults: &defaults {type: http, server: 127.0.0.1, port: 8081}
proxies:
  - <<: *defaults
    name: inherited-test
    password: "a\\u007fb"
$starterRawYaml
''',
    );
    await controller.fetchProxies();
    await waitFor(
      () => controller.proxyGroups.isNotEmpty,
      reason: 'profile applied to running core',
    );

    final firstPid = controller.coreProcessPid;
    final subscription = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => subscription.close(force: true));
    final profilePort = await PlatformAdapter.pickFreePort(
      udp: true,
      excluding: port,
    );
    final originalSource = 'mixed-port: $profilePort\n$starterRawYaml';
    var reply = originalSource;
    subscription.listen((request) async {
      request.response.headers.contentType = ContentType(
        'text',
        'plain',
        charset: 'utf-8',
      );
      request.response.write(reply);
      await request.response.close();
    });
    await controller.addUrlProfile(
      name: 'Fixture',
      url: 'http://127.0.0.1:${subscription.port}/sub',
    );
    final active = controller.activeProfileId;
    final good = controller.activeProfile.rawYaml;
    expect(good, originalSource.trim());
    expect(
      controller.mixedPort,
      port,
      reason: 'A hot reload keeps the active listener',
    );
    final file = File('${tempDir.path}/profiles-v2.json');
    final saved = await file.readAsBytes();
    if (!Platform.isWindows) expect((await file.stat()).mode & 0x3f, 0);
    reply = jsonEncode({'code': 403, 'message': 'expired'});
    expect(await controller.updateProfile(active), isFalse);
    expect(controller.activeProfile.rawYaml, good);
    expect(await file.readAsBytes(), saved);
    expect(controller.coreProcessPid, firstPid);
    await controller.fetchProxies();
    expect(controller.proxyGroups.map((group) => group.name), contains('默认代理'));
    if (Platform.isLinux) {
      final args = (await File(
        '/proc/$firstPid/cmdline',
      ).readAsString()).split('\x00');
      expect(args, isNot(contains('--secret')));
      expect(args, contains('--secret-file'));
      expect(
        await File(args[args.indexOf('--secret-file') + 1]).exists(),
        isFalse,
      );
    }
    // The supervisor restarts the core automatically if it crashes.
    expect(firstPid, isNotNull);
    Process.killPid(firstPid!, ProcessSignal.sigkill);
    await waitFor(
      () =>
          controller.coreProcessPid != null &&
          controller.coreProcessPid != firstPid &&
          controller.running,
      reason: 'supervisor auto-restart',
    );
    expect(controller.coreError, isNull);
    expect(controller.mixedPort, profilePort);
    final prefs = await SharedPreferences.getInstance();
    for (var round = 1; round <= 2; round++) {
      await controller.stopLocal();
      expect(controller.running, isFalse, reason: 'stopped in round $round');
      final busy = round == 1
          ? await RawDatagramSocket.bind(
              InternetAddress.loopbackIPv4,
              profilePort,
              reuseAddress: false,
            )
          : null;
      try {
        await controller.startLocal();
        await waitFor(
          () => controller.running,
          reason: 'restart in round $round',
        );
        final live = controller.mixedPort;
        expect(live, busy == null ? equals(profilePort) : isNot(profilePort));
        final tcp = await Socket.connect(InternetAddress.loopbackIPv4, live);
        try {
          tcp.add([5, 1, 0]);
          expect(
            await tcp
                .expand((b) => b)
                .take(2)
                .toList()
                .timeout(const Duration(seconds: 3)),
            [5, 0],
          );
        } finally {
          tcp.destroy();
        }
        final savedSettings =
            jsonDecode(prefs.getString('cx_settings_v1')!) as Map;
        expect(savedSettings, isNot(contains('mixedPort')));
      } finally {
        busy?.close();
      }
      expect(controller.coreError, isNull, reason: 'no error in round $round');
      expect(controller.coreVersion, contains('v1.19'));
    }
  });
}
