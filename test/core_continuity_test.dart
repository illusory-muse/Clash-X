import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clashx/client/runtime_snapshot.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_lifecycle.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/core/desktop_core_session.dart';
import 'package:clashx/state/core/profile_transaction.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

// Only the reply and health probes are fault-injected. The process, command
// handler, receipt read-back and TCP tunnel are real.
class _ProbeApi extends MihomoApi {
  _ProbeApi(String baseUrl, String secret)
    : super(baseUrl: baseUrl, secret: secret);

  bool offline = false;
  bool loseReply = false;
  int submitted = 0;

  @override
  Future<ControlState> sendCommand(Map<String, dynamic> command) async {
    submitted++;
    final receipt = await super.sendCommand(command);
    if (loseReply) {
      loseReply = false;
      throw ApiException.timeout();
    }
    return receipt;
  }

  @override
  Future<String> getVersion() {
    if (offline) throw ApiException.timeout();
    return super.getVersion();
  }
}

class _Launcher extends CoreLauncher {
  _Launcher(this.home);
  final Directory home;
  int launches = 0;

  @override
  Future<CoreSession> prepare({
    required CoreTarget target,
    required AppSettings settings,
    required Profile? profile,
    required bool elevated,
  }) async {
    launches++;
    final port = await PlatformAdapter.pickFreePort(udp: true);
    final control = await PlatformAdapter.pickFreePort(excluding: port);
    final file = File.fromUri(home.uri.resolve('runtime.yaml'));
    await file.writeAsString(
      'mixed-port: $port\nallow-lan: false\ntun: {enable: false}\nrules: ["MATCH,DIRECT"]\n',
    );
    final random = Random.secure();
    final secret = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    return DesktopCoreSession(
      _ProbeApi('http://127.0.0.1:$control', secret),
      mixedPort: port,
      configuredMixedPort: port,
      home: home.path,
      runtimePath: file.path,
      seedHome: '',
      elevated: false,
    );
  }
}

Future<List<int>> _read(StreamIterator<int> bytes, int count) async {
  final result = <int>[];
  while (result.length < count) {
    if (!await bytes.moveNext().timeout(const Duration(seconds: 3))) {
      fail('The original SOCKS connection was closed');
    }
    result.add(bytes.current);
  }
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a live SOCKS tunnel survives repeated control failures without restarting the desktop core',
    () async {
      if (Platform.environment['CLASHX_CORE_BIN'] == null) {
        markTestSkipped('Set CLASHX_CORE_BIN to a native core executable');
        return;
      }
      final original = Directory.current;
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final home = await Directory.systemTemp.createTemp('cx-continuity-');
      final launcher = _Launcher(home);
      final settings = SettingsStore(MemoryStore());
      final diagnostics = <String>[];
      final restored = Completer<void>();
      final core = CoreLifecycle(
        target: CoreTarget.desktop,
        settings: settings,
        launcher: launcher,
        profile: () => null,
        onWebProfiles: (_) => fail('unexpected Web session'),
        onError: fail,
        onChanged: () {},
        onDiagnostic: (message) {
          diagnostics.add(message);
          if (diagnostics.length == 2) restored.complete();
        },
      );
      addTearDown(() async {
        await core.shutdown();
        core.dispose();
        Directory.current = original;
        HttpOverrides.global = overrides;
        await home.delete(recursive: true);
      });
      final echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(echo.close);
      echo.listen((peer) => peer.listen(peer.add, onDone: peer.destroy));
      await core.start();
      final pid = core.pid;
      expect(pid, isNotNull, reason: '启动失败：${core.error}；$diagnostics');
      final api = core.api! as _ProbeApi;
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        core.mixedPort!,
      );
      addTearDown(socket.destroy);
      final bytes = StreamIterator(socket.expand((chunk) => chunk));
      addTearDown(bytes.cancel);
      socket.add([5, 1, 0]);
      expect(await _read(bytes, 2), [5, 0]);
      socket.add([5, 1, 0, 1, 127, 0, 0, 1, echo.port >> 8, echo.port & 255]);
      expect((await _read(bytes, 10)).take(4), [5, 0, 0, 1]);
      final port = core.mixedPort!;
      final before = await File.fromUri(
        home.uri.resolve('runtime.yaml'),
      ).readAsString();
      var commits = 0;
      Future<void> replace(String yaml) => core.applyProfile(
        null,
        ProfileTransaction(
          candidate: () => yaml,
          previous: () => before,
          commit: ([publish]) => publish!(
            StagedProfile('test-catalog', () async {
              commits++;
              throw const FileSystemException('simulated rename failure');
            }),
          ),
        ),
      );
      final conflict = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(conflict.close);
      final candidate =
          'mixed-port: $port\nmode: direct\ntun: {enable: false}\nproxy-groups: [{name: temporary, type: select, proxies: [DIRECT]}]\nrules: ["MATCH,DIRECT"]\n';
      await expectLater(
        replace('${candidate}port: ${conflict.port}\n'),
        throwsA(isA<ApiException>()),
      );
      expect(commits, 0);
      // Only one candidate write is allowed despite losing its response.
      // The disk error must then compensate the exact accepted version.
      final attempts = api.submitted;
      api.loseReply = true;
      await expectLater(
        replace(candidate),
        throwsA(isA<FileSystemException>()),
      );
      expect(commits, 1);
      expect(api.loseReply, isFalse);
      expect(api.submitted - attempts, 2);
      final live = await api.control.snapshot();
      expect(live.mode, 'rule');
      expect(live.lastOperation?.outcome, CommandOutcome.applied);
      expect((await api.getConfigs())['mode'], 'rule');
      expect((await api.getProxies()).containsKey('temporary'), isFalse);
      for (var sample = 0; sample < 6; sample++) {
        api.offline = sample > 0 && sample < 5;
        if (sample > 0) core.setForeground(true);
        final payload = [sample, 42, 99];
        socket.add(payload);
        expect(await _read(bytes, payload.length), payload);
        expect(core.pid, pid);
        expect(core.running, isTrue);
      }
      await restored.future.timeout(const Duration(seconds: 4));
      expect(diagnostics, hasLength(2));
      expect(launcher.launches, 1);
      expect(await api.getVersion(), isNotEmpty);
    },
  );
}
