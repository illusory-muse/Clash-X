@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/utils/format.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

    final controller = AppController();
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
    await waitFor(
      () => controller.proxyGroups.isNotEmpty,
      reason: 'profile applied to running core',
    );

    // The supervisor restarts the core automatically if it crashes.
    final firstPid = controller.coreProcessPid;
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

    for (var round = 1; round <= 2; round++) {
      await controller.stopLocal();
      expect(controller.running, isFalse, reason: 'stopped in round $round');
      await Future<void>.delayed(const Duration(milliseconds: 300));

      await controller.startLocal();
      await waitFor(
        () => controller.running,
        reason: 'restart in round $round',
      );
      expect(controller.mixedPort, port);
      expect(controller.coreError, isNull, reason: 'no error in round $round');
      expect(controller.coreVersion, contains('v1.19'));
    }
  });
}
