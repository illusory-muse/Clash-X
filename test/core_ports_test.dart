import 'dart:convert';
import 'dart:io';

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
          expect(session.mixedPort, isNot(profilePort));
          expect(session.configuredMixedPort, isNull);
          final configs = await session.api.getConfigs();
          expect(configs['mixed-port'], session.mixedPort);
          expect(configs['unified-delay'], explicit ?? false);
          expect(configs['find-process-mode'], 'strict');
        },
      );
    }
  }

  test('settings never infer proxy intent from an incomplete record', () {
    final storage = MemoryStore();
    final store = SettingsStore(storage)..load();
    expect(store.value.proxyEnabled, isFalse);
    for (final key in [
      'proxyEnabled',
      'resumeTunEnabled',
      'resumeSystemProxyEnabled',
    ]) {
      final values = AppSettings(
        tunEnabled: true,
        systemProxyEnabled: true,
      ).toJson()..remove(key);
      final raw = jsonEncode(values);
      storage.settingsSnapshot = raw;
      expect(store.load, throwsA(isA<CoreException>()));
      expect(store.value.proxyEnabled, isFalse);
      expect(storage.settingsSnapshot, raw);
    }
  });

  test('desktop launcher owns mixed-port and falls back when it is busy', () async {
    final dir = await _useCoreDirectory();
    final ServerSocket occupied;
    try {
      occupied = await ServerSocket.bind(host, 7890);
    } on SocketException {
      markTestSkipped('default mixed port 7890 is already in use');
      return;
    }
    final profile = profileWithPort(41234);
    final settings = AppSettings();
    Future<CoreSession> prepare() => const CoreLauncher().prepare(
      target: CoreTarget.desktop,
      settings: settings,
      profile: profile,
      elevated: false,
    );
    try {
      final first = await prepare();
      addTearDown(first.detach);
      expect(first.mixedPort, isNot(7890));
      expect(first.mixedPort, isNot(41234));
      expect(first.configuredMixedPort, isNull);
      expect(await runtimePort(dir), first.mixedPort);
    } finally {
      await occupied.close();
    }
    final second = await prepare();
    addTearDown(second.detach);
    expect(second.mixedPort, 7890);
    expect(second.configuredMixedPort, isNull);
    expect(await runtimePort(dir), 7890);
    expect(settings.toJson(), isNot(contains('mixedPort')));
  });

  for (final busy in ['tcp', 'udp', 'neither']) {
    test('mixed port allocation with $busy already in use', () async {
      final dir = await _useCoreDirectory();
      ServerSocket? tcp;
      RawDatagramSocket? udp;
      try {
        tcp = await ServerSocket.bind(host, 7890);
      } on SocketException {
        markTestSkipped('default mixed port 7890 is already in use');
        return;
      }
      try {
        udp = await RawDatagramSocket.bind(host, 7890, reuseAddress: false);
      } on SocketException {
        // UDP 7890 is occupied by something else; only TCP is ours.
      }
      if (busy == 'tcp') {
        udp?.close();
        udp = null;
      } else {
        await tcp.close();
        tcp = null;
      }
      if (busy == 'neither') {
        udp?.close();
        udp = null;
      }
      addTearDown(() async {
        await tcp?.close();
        udp?.close();
      });
      final settings = AppSettings();
      final session = await const CoreLauncher().prepare(
        target: CoreTarget.desktop,
        settings: settings,
        profile: profileWithPort(41234),
        elevated: false,
      );
      addTearDown(session.detach);
      final chosen = session.mixedPort!;
      expect(chosen, busy == 'neither' ? equals(7890) : isNot(7890));
      expect(chosen, isNot(41234));
      expect(Uri.parse(session.api.baseUrl).port, isNot(chosen));
      expect(session.configuredMixedPort, isNull);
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
