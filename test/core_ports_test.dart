import 'dart:io';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final host = InternetAddress.loopbackIPv4;

  final binary = Platform.environment['CLASHX_CORE_BIN'];
  if (binary != null) {
    test(
      'a UDP conflict still leaves a working local proxy, not just a controller',
      () async {
        final dir = await Directory.systemTemp.createTemp('clashx-udp-');
        final oldDirectory = Directory.current;
        final oldOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        PlatformAdapter.dataDirOverride = dir.path;
        addTearDown(() async {
          Directory.current = oldDirectory;
          HttpOverrides.global = oldOverrides;
          PlatformAdapter.dataDirOverride = null;
          await dir.delete(recursive: true);
        });
        final occupied = await RawDatagramSocket.bind(
          host,
          0,
          reuseAddress: false,
        );
        addTearDown(occupied.close);
        final session = await const CoreLauncher().prepare(
          target: CoreTarget.desktop,
          settings: AppSettings(mixedPort: occupied.port),
          profile: null,
          elevated: false,
        );
        addTearDown(session.close);
        final status = await session.start(() {});
        expect(status.version, isNotEmpty);
        expect(session.mixedPort, isNot(occupied.port));
        final client = await Socket.connect(
          host,
          session.mixedPort!,
          timeout: const Duration(seconds: 2),
        );
        addTearDown(client.destroy);
        client.add([5, 1, 0]);
        final reply = await client
            .expand((chunk) => chunk)
            .take(2)
            .toList()
            .timeout(const Duration(seconds: 2));
        expect(reply, [5, 0]);
      },
    );
  }

  for (final busy in ['tcp', 'udp', 'neither']) {
    test('mixed port allocation with $busy already in use', () async {
      final dir = await Directory.systemTemp.createTemp('clashx-port-');
      PlatformAdapter.dataDirOverride = dir.path;
      addTearDown(() async {
        PlatformAdapter.dataDirOverride = null;
        await dir.delete(recursive: true);
      });
      final tcp = await ServerSocket.bind(host, 0);
      final requested = tcp.port;
      final udp = await RawDatagramSocket.bind(
        host,
        requested,
        reuseAddress: false,
      );
      if (busy == 'tcp') {
        addTearDown(tcp.close);
      } else {
        await tcp.close();
      }
      if (busy == 'udp') {
        addTearDown(udp.close);
      } else {
        udp.close();
      }
      final settings = AppSettings(mixedPort: requested);
      final session = await const CoreLauncher().prepare(
        target: CoreTarget.desktop,
        settings: settings,
        profile: null,
        elevated: false,
      );
      addTearDown(session.detach);
      final chosen = session.mixedPort!;
      expect(chosen, busy == 'neither' ? equals(requested) : isNot(requested));
      expect(Uri.parse(session.api.baseUrl).port, isNot(chosen));
      expect(settings.mixedPort, requested);
      final runtime = await File(
        '${dir.path}/core/runtime.yaml',
      ).readAsString();
      expect(tryParseYamlMap(runtime)!['mixed-port'], chosen);
      final tcpCheck = await ServerSocket.bind(host, chosen);
      addTearDown(tcpCheck.close);
      final udpCheck = await RawDatagramSocket.bind(
        host,
        chosen,
        reuseAddress: false,
      );
      addTearDown(udpCheck.close);
    });
  }
}
