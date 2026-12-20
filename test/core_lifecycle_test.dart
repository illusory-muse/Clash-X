import 'dart:async';
import 'dart:io';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/services/mihomo_stream_client.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/android_core_session.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_lifecycle.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/core/desktop_proxy.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Storage implements KeyValueStore {
  Completer<void>? loading;
  bool failWrites = false;

  @override
  Future<void> load() async => loading?.future;

  @override
  String? getString(String key) => null;

  @override
  Future<void> setString(String key, String value) async {
    if (failWrites) throw StateError('write failed');
  }
}

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://127.0.0.1:5555', secret: '');

  Future<String> Function() version = () async => 'vTest';
  int closes = 0;

  @override
  Future<String> getVersion() => version();

  @override
  Future<Map<String, dynamic>> getConfigs() async => {};

  @override
  Future<Map<String, dynamic>> getCxInfo() async => {};

  @override
  Future<Map<String, dynamic>> getProxies() async => {};

  @override
  Future<Map<String, dynamic>> getProviderProxies() async => {};

  @override
  Future<Map<String, dynamic>> getConnections() async => {};

  @override
  Future<ExitIpInfo> checkExitIp({bool direct = false}) async =>
      ExitIpInfo(ip: '192.0.2.1', region: 'Test');

  @override
  void close() {
    closes++;
    super.close();
  }
}

class _Streams extends MihomoStreamClient {
  @override
  void start({
    required Uri trafficUri,
    required Uri logsUri,
    required void Function(Map<String, dynamic> event) onTraffic,
    required void Function(Map<String, dynamic> event) onLog,
  }) {}
}

class _Session extends CoreSession {
  _Session({super.mixedPort}) : super(_Api());

  late VoidCallback exit;
  int starts = 0;
  int stops = 0;
  Completer<void>? starting;
  Completer<void>? stopping;

  @override
  Future<CoreStatus> start(VoidCallback onExit) async {
    starts++;
    exit = onExit;
    await starting?.future;
    return const CoreStatus('vTest');
  }

  @override
  Future<void> stop({required bool fast}) async {
    stops++;
    await stopping?.future;
  }
}

class _Launcher implements CoreLauncher {
  _Launcher(this.sessions);
  final List<CoreSession> sessions;
  int attempts = 0;

  @override
  Future<CoreSession> prepare({
    required CoreTarget target,
    required AppSettings settings,
    required Profile? profile,
    required bool elevated,
  }) async => sessions[attempts++];
}

class _Harness {
  _Harness(this.target, List<CoreSession> sessions)
    : launcher = _Launcher(sessions) {
    store = SettingsStore(storage);
    core = CoreLifecycle(
      target: target,
      launcher: launcher,
      profile: () => null,
      settings: store,
      onChanged: () => phases.add(core.phase),
      onError: errors.add,
      writeProxy:
          ({
            required enable,
            required host,
            required port,
            fast = false,
          }) async {
            writes.add((enabled: enable, fast: fast));
            if (!enable) await proxyRestore?.future;
          },
    );
    addTearDown(core.dispose);
  }

  final CoreTarget target;
  final _Launcher launcher;
  final storage = _Storage();
  late final SettingsStore store;
  late final CoreLifecycle core;
  final phases = <CorePhase>[];
  final errors = <String>[];
  final writes = <({bool enabled, bool fast})>[];
  Completer<void>? proxyRestore;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final quit in [true, false]) {
    test(
      'early ${quit ? 'shutdown' : 'dispose'} cancels initialization',
      () async {
        final storage = _Storage()..loading = Completer();
        final launcher = _Launcher([]);
        final c = AppController(
          target: CoreTarget.desktop,
          storage: storage,
          launcher: launcher,
        );
        var notifications = 0;
        c.addListener(() => notifications++);
        final init = c.initialize();
        if (quit) await c.shutdown(fast: true);
        c.dispose();
        storage.loading!.complete();
        await init;
        expect(notifications, 0);
        expect(launcher.attempts, 0);
        expect(c.loaded, isFalse);
      },
    );
  }

  testWidgets('a late startup cannot reopen a closed lifecycle', (
    tester,
  ) async {
    final session = _Session()..starting = Completer();
    final h = _Harness(CoreTarget.desktop, [session]);
    final connecting = h.core.start();
    await tester.pump();
    expect(session.starts, 1);
    await Future.wait([h.core.shutdown(), h.core.shutdown()]);
    session.starting!.complete();
    await connecting;
    await tester.pump(const Duration(seconds: 10));
    expect(h.core.phase, CorePhase.closed);
    expect(h.core.running, isFalse);
    expect(session.stops, 1);
    expect(h.launcher.attempts, 1);
  });

  testWidgets(
    'manual reconnect waits for loss cleanup and cancels the pending retry',
    (tester) async {
      final old = _Session()..stopping = Completer();
      final replacement = _Session();
      final h = _Harness(CoreTarget.desktop, [old, replacement]);
      await h.core.start();
      old.exit();
      final reconnect = h.core.start();
      await tester.pump();
      expect(h.core.phase, CorePhase.stopping);
      expect(replacement.starts, 0);
      old.stopping!.complete();
      await reconnect;
      old.exit();
      await tester.pump(const Duration(seconds: 2));
      expect(h.launcher.attempts, 2);
      expect(h.core.api, same(replacement.api));
      expect(replacement.stops, 0);
      expect(h.core.error, isNull);
      await h.core.shutdown();
    },
  );

  testWidgets(
    'late failures cannot terminate a replacement or advance its failure counter',
    (tester) async {
      final old = _Session();
      final next = _Session();
      final h = _Harness(CoreTarget.desktop, [old, next]);
      final pending = Completer<String>();
      var checks = 0;
      (old.api as _Api).version = () async {
        if (++checks == 1) throw ApiException('first failure');
        return pending.future;
      };
      await h.core.start();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(checks, 2);
      await h.core.setTun(true);
      pending.completeError(ApiException('stale failure'));
      (next.api as _Api).version = () async =>
          throw ApiException('new failure');
      await tester.pump(const Duration(seconds: 5));
      expect(h.core.api, same(next.api));
      expect(next.stops, 0);
      expect(h.errors, isEmpty);
      await h.core.shutdown();
    },
  );

  test(
    'failed settings write does not prevent stop or later restarts',
    () async {
      final first = _Session();
      final next = _Session();
      final h = _Harness(CoreTarget.desktop, [first, next]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      h.storage.failWrites = true;
      await h.core.stop();
      expect(first.stops, 1);
      expect(h.core.phase, CorePhase.idle);
      expect(h.errors.single, contains('write failed'));
      expect(h.writes.last.enabled, isFalse);
      await h.core.start();
      await h.core.stop();
      expect(next.stops, 1);
    },
  );

  testWidgets('failed start does not commit a replacement port', (
    tester,
  ) async {
    final failed = _Session(mixedPort: 40001)..starting = Completer();
    final ready = _Session(mixedPort: 40002);
    final h = _Harness(CoreTarget.desktop, [failed, ready]);
    final start = h.core.start();
    await tester.pump();
    failed.starting!.completeError(CoreException('not ready'));
    await start;
    expect(h.store.value.mixedPort, 7890);
    expect(failed.stops, 1);
    await h.core.start();
    expect(h.store.value.mixedPort, 40002);
    expect(h.launcher.attempts, 2);
    await h.core.shutdown();
  });

  testWidgets('failed teardown is retried without closing the client twice', (
    tester,
  ) async {
    final first = _Session()..stopping = Completer();
    final second = _Session();
    final h = _Harness(CoreTarget.desktop, [first, second]);
    await h.core.start();
    final stop = h.core.stop();
    await tester.pump();
    first.stopping!.completeError(CoreException('stop failed'));
    await stop;
    expect(h.core.error, 'stop failed');
    expect(h.core.phase, CorePhase.idle);
    first.stopping = Completer();
    final retry = h.core.start();
    await tester.pump();
    expect(first.stops, 2);
    expect((first.api as _Api).closes, 1);
    expect(second.starts, 0);
    first.stopping!.complete();
    await retry;
    expect(h.core.api, same(second.api));
    await h.core.shutdown();
  });

  testWidgets('disabling takeover during crash recovery clears the OS proxy', (
    tester,
  ) async {
    final first = _Session();
    final h = _Harness(CoreTarget.desktop, [first, _Session()]);
    await h.core.start();
    await h.core.toggleMaster();
    first.exit();
    await tester.pump();
    expect(h.core.running, isFalse);
    await h.core.toggleMaster();
    expect(h.writes.map((entry) => entry.enabled), [true, false]);
    await tester.pump(const Duration(seconds: 1));
    expect(h.core.running, isTrue);
    expect(h.store.value.proxyEnabled, isFalse);
    expect(h.writes, hasLength(2));
    await h.core.shutdown();
  });

  testWidgets('fast quit still waits for macOS proxy restoration', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final session = _Session();
    final h = _Harness(CoreTarget.desktop, [session]);
    await h.core.start();
    await h.core.setSystemProxy(true);
    h.proxyRestore = Completer();
    var exited = false;
    final done = h.core.shutdown(fast: true).then((_) => exited = true);
    await tester.pump(const Duration(seconds: 3));
    expect(exited, isFalse);
    expect(session.stops, 0);
    expect(h.writes.last, (enabled: false, fast: false));
    h.proxyRestore!.complete();
    await done;
    expect(session.stops, 1);
    expect(exited, isTrue);
    expect(
      ShutdownPolicy(fast: true, platform: TargetPlatform.windows).totalTimeout,
      const Duration(milliseconds: 1100),
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'hosted loss keeps the server error and only reconnects on request',
    (tester) async {
      final old = _Api();
      final next = _Api();
      final launcher = _Launcher([WebCoreSession(old), WebCoreSession(next)]);
      final c = AppController(
        target: CoreTarget.web,
        launcher: launcher,
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      await c.connectWeb();
      old.version = () async => throw ApiException('backend offline');
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(c.coreError, 'backend offline');
      expect(c.running, isFalse);
      expect(old.closes, 1);
      expect(launcher.attempts, 1);
      await c.reconnect();
      expect(c.coreError, isNull);
      expect(c.running, isTrue);
      await c.shutdown();
    },
  );

  group('Android', () {
    const channel = MethodChannel('com.clashx/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late bool started;
    late bool vpn;
    late List<String> calls;
    late bool rejectVpn;
    late bool rejectNextReload;
    Completer<void>? stopping;
    Completer<bool>? permission;

    setUp(() {
      permission = null;
      started = false;
      vpn = false;
      rejectVpn = false;
      rejectNextReload = false;
      stopping = null;
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'startCore':
            started = true;
            vpn = false;
            return true;
          case 'stopVpn':
            await stopping?.future;
            started = false;
            vpn = false;
            return true;
          case 'getVpnState':
            return {
              'running': started,
              'started': started,
              'vpnActive': vpn,
              if (rejectVpn) 'error': 'VPN failed',
            };
          case 'prepareVpn':
            return await permission?.future ?? true;
          case 'setVpnEnabled':
            if (rejectNextReload) {
              rejectNextReload = false;
              started = false;
              vpn = false;
              throw PlatformException(code: 'config', message: 'bad config');
            }
            if (rejectVpn) {
              throw PlatformException(code: 'vpn', message: 'VPN failed');
            }
            vpn = call.arguments['enabled'] as bool;
            return true;
          default:
            throw UnsupportedError(call.method);
        }
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    AndroidCoreSession session(_Api api, AppSettings settings) =>
        AndroidCoreSession(
          api,
          homeDir: '/test',
          runtimePath: '/test/runtime.yaml',
          settings: settings,
        );

    testWidgets(
      'readiness failure stops native core before retry; saved intent is not the switch state',
      (tester) async {
        final settings = AppSettings(proxyEnabled: true);
        final first = _Api()
          ..version = () async => throw CoreException('controller failed');
        final launcher = _Launcher([
          session(first, settings),
          session(_Api(), settings),
        ]);
        final c = AppController(
          target: CoreTarget.android,
          launcher: launcher,
          streams: _Streams(),
        )..settings = settings;
        addTearDown(c.dispose);
        stopping = Completer();
        final failed = c.reconnect();
        await tester.pump();
        expect(calls.last, 'stopVpn');
        expect(c.masterBusy, isTrue);
        expect(c.proxyMasterOn, isFalse);
        expect(c.settings.proxyEnabled, isTrue);
        stopping!.complete();
        await failed;
        expect(c.coreError, 'controller failed');
        expect(started, isFalse);
        expect(c.proxyMasterOn, isFalse);
        await c.togglePower();
        expect(c.running, isTrue);
        expect(c.proxyMasterOn, isTrue);
        expect(calls.where((c) => c == 'startCore'), hasLength(2));
        await c.shutdown();
      },
    );

    test(
      'active VPN reloads once and restores the working file on failure',
      () async {
        final dir = await Directory.systemTemp.createTemp('cx-android-reload-');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/runtime.yaml');
        await file.writeAsString('mode: rule');
        final settings = AppSettings(proxyEnabled: true);
        final native = AndroidCoreSession(
          _Api(),
          homeDir: dir.path,
          runtimePath: file.path,
          settings: settings,
        );
        final h = _Harness(CoreTarget.android, [native]);
        h.store.value = settings;
        await h.core.start();
        expect(h.core.vpnActive, isTrue);
        calls.clear();
        await h.core.applyConfig(() => 'mode: direct');
        expect(await file.readAsString(), 'mode: direct');
        expect(calls.where((s) => s == 'setVpnEnabled'), hasLength(1));
        expect(calls, isNot(contains('startCore')));
        expect(calls, isNot(contains('prepareVpn')));
        calls.clear();
        rejectNextReload = true;
        await expectLater(
          h.core.applyConfig(() => 'mode: global'),
          throwsA(isA<CoreException>()),
        );
        expect(await file.readAsString(), 'mode: direct');
        expect(calls.where((s) => s == 'startCore'), hasLength(1));
        expect(calls.where((s) => s == 'setVpnEnabled'), hasLength(2));
        expect(h.core.vpnActive, isTrue);
        expect(h.core.phase, CorePhase.running);
        await h.core.shutdown();
      },
    );

    testWidgets('detaching during VPN consent cannot enable a late VPN', (
      tester,
    ) async {
      final settings = AppSettings();
      final api = _Api();
      final h = _Harness(CoreTarget.android, [session(api, settings)]);
      h.store.value = settings;
      await h.core.start();
      permission = Completer();
      final toggle = h.core.toggleMaster();
      await tester.pump();
      expect(calls.last, 'prepareVpn');
      h.core.dispose();
      permission!.complete(true);
      await toggle;
      expect(calls, isNot(contains('setVpnEnabled')));
      expect(calls, isNot(contains('stopVpn')));
      expect(api.closes, 1);
      expect(h.core.phase, CorePhase.closed);
    });

    testWidgets('detaching an Activity leaves its existing VPN alone', (
      tester,
    ) async {
      final settings = AppSettings(proxyEnabled: true);
      final api = _Api();
      final h = _Harness(CoreTarget.android, [session(api, settings)]);
      h.store.value = settings;
      await h.core.start();
      expect(h.core.vpnActive, isTrue);
      h.core.dispose();
      final count = calls.length;
      await tester.pump(const Duration(seconds: 15));
      expect(calls, hasLength(count));
      expect(calls, isNot(contains('stopVpn')));
      expect(vpn, isTrue);
      expect(api.closes, 1);
    });

    testWidgets(
      'VPN rejection leaves the recovered local core running through health checks',
      (tester) async {
        final settings = AppSettings();
        final h = _Harness(CoreTarget.android, [session(_Api(), settings)]);
        h.store.value = settings;
        await h.core.start();
        rejectVpn = true;
        await h.core.toggleMaster();
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 5));
        expect(h.core.running, isTrue);
        expect(h.core.vpnActive, isFalse);
        expect(h.errors, ['VPN failed']);
        expect(calls, isNot(contains('stopVpn')));
        rejectVpn = false;
        await h.core.toggleMaster();
        expect(h.core.vpnActive, isTrue);
        vpn = false;
        await tester.pump(const Duration(seconds: 5));
        expect(h.core.vpnActive, isFalse);
        await h.core.shutdown();
      },
    );
  });
}
