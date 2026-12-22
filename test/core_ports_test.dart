import 'dart:convert';
import 'dart:io';

import 'package:clashx/domain/runtime_config.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

Profile profileWithPort(int port) => Profile(
  id: 'profile_port',
  name: 'Profile Port',
  rawYaml: 'mixed-port: $port\nrules: ["MATCH,DIRECT"]',
  updatedAt: DateTime(2026),
);

Future<Directory> _useCoreDirectory() async {
  final dir = await Directory.systemTemp.createTemp('clashx-port-');
  PlatformAdapter.dataDirOverride = dir.path;
  addTearDown(() async {
    PlatformAdapter.dataDirOverride = null;
    await dir.delete(recursive: true);
  });
  return dir;
}

Future<void> _useRealCoreDirectory() async {
  await _useCoreDirectory();
  final oldDirectory = Directory.current;
  final oldOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  addTearDown(() {
    Directory.current = oldDirectory;
    HttpOverrides.global = oldOverrides;
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final host = InternetAddress.loopbackIPv4;

  Future<int> freePort([String bindHost = '127.0.0.1']) async {
    final socket = await ServerSocket.bind(bindHost, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  Future<Object?> runtimePort(Directory dir) async {
    final runtime = await File('${dir.path}/core/runtime.yaml').readAsString();
    return tryParseYamlMap(runtime)!['mixed-port'];
  }

  test(
    'the Android launcher reuses native connection data without rewriting the active runtime',
    () async {
      final home = await _useCoreDirectory();
      final runtime = File('${home.path}/core/runtime.yaml');
      await runtime.create(recursive: true);
      const yaml = 'mixed-port: 31891\nmode: direct\n';
      await runtime.writeAsString(yaml);
      const channel = MethodChannel('com.clashx/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var address = '127.0.0.1:31892';
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getCoreConnection');
        return {
          'controller': address,
          'secret': 'test-only',
          'mixedPort': 31891,
          'lease': 'test-lease',
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<CoreSession> prepare() => const CoreLauncher().prepare(
        target: CoreTarget.android,
        settings: AppSettings(),
        profile: null,
        elevated: false,
      );
      final session = await prepare();
      addTearDown(session.detach);
      expect(session.api.baseUrl, 'http://127.0.0.1:31892');
      expect(session.mixedPort, 31891);
      expect(await runtime.readAsString(), yaml);
      address = '192.0.2.10:31892';
      await expectLater(prepare(), throwsA(isA<CoreException>()));
      expect(await runtime.readAsString(), yaml);
    },
  );

  final binary = Platform.environment['CLASHX_CORE_BIN'];
  if (binary != null) {
    test(
      'a UDP conflict still leaves a working local proxy, not just a controller',
      () async {
        await _useRealCoreDirectory();
        final occupied = await RawDatagramSocket.bind(
          host,
          0,
          reuseAddress: false,
        );
        addTearDown(occupied.close);
        final session = await const CoreLauncher().prepare(
          target: CoreTarget.desktop,
          settings: AppSettings(),
          profile: profileWithPort(occupied.port),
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

    for (final explicit in [null, true]) {
      test(
        'real core uses profile mixed-port with unified-delay=${explicit ?? 'default'}',
        () async {
          final profilePort = await freePort();
          await _useRealCoreDirectory();
          final profile = Profile(
            id: 'real',
            name: 'Real',
            rawYaml:
                'mixed-port: $profilePort\n'
                '${explicit == null ? '' : 'unified-delay: $explicit\n'}'
                'rules: ["MATCH,DIRECT"]',
            updatedAt: DateTime(2026),
          );
          final session = await const CoreLauncher().prepare(
            target: CoreTarget.desktop,
            settings: AppSettings(),
            profile: profile,
            elevated: false,
          );
          addTearDown(session.close);
          final status = await session.start(() {});
          expect(status.version, isNotEmpty);
          expect(session.mixedPort, profilePort);
          expect(session.configuredMixedPort, profilePort);
          final configs = await session.api.getConfigs();
          expect(configs['mixed-port'], profilePort);
          expect(configs['unified-delay'], explicit ?? false);
          expect(configs['find-process-mode'], 'strict');
        },
      );
    }
  }

  test(
    'legacy mixed ports are ignored and removed on the next settings write',
    () async {
      final storage = MemoryStore();
      for (final old in [31452, 'invalid', 0]) {
        storage.values['cx_settings_v1'] = jsonEncode({
          'mixedPort': old,
          'darkMode': true,
        });
        final store = SettingsStore(storage)..load();
        expect(store.value.darkMode, isTrue);
        final runtime = buildRuntimeConfig(
          profile: null,
          settings: store.value,
          isAndroid: false,
        );
        expect(tryParseYamlMap(runtime)!['mixed-port'], 7890);
        await store.save();
        expect(
          jsonDecode(storage.values['cx_settings_v1']!),
          isNot(contains('mixedPort')),
        );
      }
    },
  );

  test(
    'a released preferred port is checked again on the next launch',
    () async {
      final dir = await _useCoreDirectory();
      final occupied = await ServerSocket.bind(host, 0);
      final requested = occupied.port;
      final profile = profileWithPort(requested);
      final settings = AppSettings.fromJson({'mixedPort': 12345});
      Future<CoreSession> prepare() => const CoreLauncher().prepare(
        target: CoreTarget.desktop,
        settings: settings,
        profile: profile,
        elevated: false,
      );
      try {
        final first = await prepare();
        addTearDown(first.detach);
        expect(first.mixedPort, isNot(anyOf(requested, 12345, 7890)));
        expect(await runtimePort(dir), first.mixedPort);
      } finally {
        await occupied.close();
      }
      final second = await prepare();
      addTearDown(second.detach);
      expect(second.mixedPort, requested);
      expect(second.configuredMixedPort, requested);
      expect(await runtimePort(dir), requested);
      expect(settings.toJson(), isNot(contains('mixedPort')));
    },
  );

  for (final busy in ['tcp', 'udp', 'neither']) {
    test('mixed port allocation with $busy already in use', () async {
      final dir = await _useCoreDirectory();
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
      final settings = AppSettings();
      final session = await const CoreLauncher().prepare(
        target: CoreTarget.desktop,
        settings: settings,
        profile: profileWithPort(requested),
        elevated: false,
      );
      addTearDown(session.detach);
      final chosen = session.mixedPort!;
      expect(chosen, busy == 'neither' ? equals(requested) : isNot(requested));
      expect(Uri.parse(session.api.baseUrl).port, isNot(chosen));
      expect(session.configuredMixedPort, requested);
      expect(await runtimePort(dir), chosen);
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
