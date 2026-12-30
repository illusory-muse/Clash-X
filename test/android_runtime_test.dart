import 'dart:async';
import 'dart:convert';

import 'package:clashx/client/runtime_snapshot.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/services/android_vpn.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/state/core/android_core_session.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_lifecycle.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/core/profile_transaction.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

const _controller = '127.0.0.1:5454';

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://$_controller', secret: 'test');

  Future<String> Function() version = () async => 'test';
  int clears = 0;

  @override
  Future<void> clearConnections() async {
    clears++;
  }

  @override
  Future<String> getVersion() => version();

  @override
  Future<RuntimeSnapshot> getSnapshot() async => const RuntimeSnapshot(
    host: RuntimeHost.android,
    version: (sessionId: 'android', sequence: 0),
    mode: 'rule',
    mixedPort: 7890,
    tunEnabled: false,
    unifiedDelay: false,
    lanIps: [],
  );
}

class _Launcher extends CoreLauncher {
  _Launcher(this.session);

  final AndroidCoreSession session;
  int opened = 0;

  @override
  Future<CoreSession> prepare({
    required CoreTarget target,
    required AppSettings settings,
    required Profile? profile,
    required bool elevated,
  }) async {
    opened++;
    return session;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.clashx/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<String, Object?> state;
  late AppSettings settings;
  late AndroidCoreSession session;
  late _Api api;
  late List<String> calls;
  late Future<Object?> Function(MethodCall call) handle;

  setUp(() {
    calls = [];
    settings = AppSettings(
      perApp: PerAppRules(mode: 'whitelist', whitelist: ['a', 'b']),
    );
    api = _Api();
    session = AndroidCoreSession(
      api,
      mixedPort: 7890,
      settings: settings,
      lease: 'first',
    );
    state = {
      'controller': _controller,
      'mixedPort': 7890,
      'lease': 'first',
      'epoch': 3,
      'running': true,
      'started': true,
      'vpnActive': true,
      'perAppMode': 'whitelist',
      'packages': ['b', 'a'],
    };
    handle = (call) async {
      expectSync(call.method, 'getVpnState');
      return state;
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method != 'getCoreConnection' &&
          call.method != 'repairCatalog') {
        expectSync(call.arguments['lease'], 'first');
        expectSync(call.arguments['controller'], _controller);
      }
      return handle(call);
    });
  });

  tearDown(() {
    session.detach();
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'engine recovery updates the live port without persisting it or changing VPN',
    (tester) async {
      final storage = MemoryStore();
      final store = SettingsStore(storage)..value = settings;
      final core = CoreLifecycle(
        target: CoreTarget.android,
        settings: store,
        profile: () => null,
        launcher: _Launcher(session),
        onChanged: () {},
        onWebProfiles: (_) => fail('unexpected web session'),
        onError: fail,
      );
      addTearDown(core.dispose);
      await core.start();
      expect(core.mixedPort, 7890);
      state['mixedPort'] = 33123;
      await tester.pump(const Duration(seconds: 5));
      expect(core.mixedPort, 33123);
      expect(core.vpnActive, isTrue);
      expect(
        jsonDecode(storage.settingsSnapshot!),
        isNot(contains('mixedPort')),
      );
      expect(calls, ['getVpnState', 'getVpnState']);
      core.dispose();
    },
  );

  test('a started Android engine must report a valid port', () async {
    for (final port in [null, -1, 0, 65536, '7890']) {
      state['mixedPort'] = port;
      await expectLater(session.checkHealth(), throwsA(isA<CoreException>()));
    }
  });

  testWidgets('startup retries transient native and controller states', (
    tester,
  ) async {
    state['started'] = state['vpnActive'] = false;
    var attempts = 0;
    api.version = () async {
      if (attempts++ == 0) throw ApiException.timeout();
      return 'ready';
    };
    final start = session.start(() {});
    await tester.pump();
    expect(attempts, 0);
    state['started'] = state['vpnActive'] = true;
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    final status = await start;
    expect(status.version, 'ready');
    expect(status.vpnActive, isTrue);
    expect(calls, List.filled(3, 'getVpnState'));
  });

  testWidgets(
    'one readiness deadline covers a stuck platform read after a retry',
    (tester) async {
      final pending = Completer<Object?>();
      handle = (_) async => calls.length == 1
          ? {...state, 'started': false, 'vpnActive': false}
          : await pending.future;
      final check = expectLater(
        session.start(() {}),
        throwsA(
          isA<CoreException>().having(
            (error) => error.message,
            'timeout',
            contains('超时'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 24800));
      await check;
      pending.complete({...state, 'started': false, 'vpnActive': false});
      await tester.pump(const Duration(seconds: 1));
      expect(calls, ['getVpnState', 'getVpnState']);
    },
  );

  test(
    'a late controller response cannot replace the new applied plan',
    () async {
      final first = Completer<String>();
      final probing = Completer<void>();
      api.version = () {
        probing.complete();
        return first.future;
      };
      final old = expectLater(
        session.checkHealth(),
        throwsA(isA<CoreException>()),
      );
      await probing.future;
      api.version = () async => 'current';
      state['epoch'] = 4;
      state['vpnActive'] = false;
      expect((await session.checkHealth()).vpnActive, isFalse);
      first.complete('stale');
      await old;
      expect(session.rulesCurrent, isFalse);
      expect((await session.refreshRules()).vpnActive, isFalse);
      expect(calls, List.filled(3, 'getVpnState'));
    },
  );

  test(
    'invalid lease or applied policy is not treated as an empty session',
    () async {
      handle = (_) async => {
        'controller': null,
        'mixedPort': null,
        'secret': null,
      };
      await expectLater(
        AndroidVpnBridge.connection(),
        throwsA(isA<CoreException>()),
      );
      handle = (_) async => state;
      state['perAppMode'] = 'unknown';
      await expectLater(session.start(() {}), throwsA(isA<CoreException>()));
      state['lease'] = 'new';
      await expectLater(
        session.checkHealth(),
        throwsA(isA<AndroidSessionSuperseded>()),
      );
      expect(calls, ['getCoreConnection', 'getVpnState', 'getVpnState']);
    },
  );

  testWidgets('VPN consent can take longer than the IPC response timeout', (
    tester,
  ) async {
    state['vpnActive'] = false;
    await session.start(() {});
    final consent = Completer<bool>();
    handle = (call) async {
      if (call.method == 'prepareVpn') return consent.future;
      if (call.method == 'getVpnState') return state;
      expectSync(call.method, 'setVpnEnabled');
      state['vpnActive'] = true;
      return true;
    };
    final enabling = session.switchVpn(true);
    await tester.pump(const Duration(seconds: 40));
    expect(calls, ['getVpnState', 'prepareVpn']);
    consent.complete(true);
    expect((await enabling).vpnActive, isTrue);
  });

  test(
    'only explicit enable can request consent; the original epoch crosses the prompt',
    () async {
      state['vpnActive'] = false;
      await session.start(() {});
      handle = (call) async {
        if (call.method == 'getVpnState') return state;
        expect(call.arguments['epoch'], 3);
        if (call.method == 'prepareVpn') {
          state['epoch'] = 4;
          return true;
        }
        throw PlatformException(code: 'revoked', message: 'revoked');
      };
      await expectLater(session.switchVpn(true), throwsA(isA<CoreException>()));
      expect((await session.waitForRecovery()).vpnActive, isFalse);
      expect(calls, [
        'getVpnState',
        'prepareVpn',
        'setVpnEnabled',
        'getVpnState',
      ]);
    },
  );

  late _Launcher launcher;
  late MemoryStore storage;
  late List<String> errors;
  CoreLifecycle open() {
    launcher = _Launcher(session);
    storage = MemoryStore();
    errors = [];
    final core = CoreLifecycle(
      target: CoreTarget.android,
      settings: SettingsStore(storage)..value = settings,
      profile: () => null,
      onChanged: () {},
      onError: errors.add,
      onWebProfiles: (_) {},
      launcher: launcher,
    );
    addTearDown(core.dispose);
    return core;
  }

  test(
    'native config rejection is classified as a configuration failure',
    () async {
      handle = (call) async {
        expectSync(call.method, 'startCore');
        throw PlatformException(code: 'config_invalid', message: '配置无效');
      };
      final bridge = AndroidVpnBridge('first', _controller);
      await expectLater(
        bridge.startCore('secret', AndroidRuntime('mode: rule', null)),
        throwsA(
          isA<CoreStartupRejected>().having(
            (error) => error.kind,
            'kind',
            CoreFailureKind.config,
          ),
        ),
      );
    },
  );

  test(
    'offline Android repairs only publish with the supervisor’s approval',
    () async {
      final core = open();
      var saved = false;
      final transaction = ProfileTransaction(
        candidate: () => 'rules: ["MATCH,DIRECT"]',
        previous: () => fail('an inactive runtime has no rollback payload'),
        commit: ([publish]) async {
          await publish!(const StagedProfile.service('staged'));
          saved = true;
        },
      );
      handle = (call) async {
        expectSync(call.method, 'repairCatalog');
        expectSync(call.arguments, {'catalogPath': 'staged'});
        throw PlatformException(code: 'core_stopped', message: 'VPN 正在恢复');
      };
      await expectLater(
        core.applyProfile(null, transaction),
        throwsA(isA<CoreStopped>()),
      );
      expect(saved, isFalse);
      handle = (_) async => true;
      await core.applyProfile(null, transaction);
      expect(saved, isTrue);
      expect(calls, ['repairCatalog', 'repairCatalog']);
      expect(launcher.opened, 0);
    },
  );

  test(
    'Android uses catalog origin, not a marker in the YAML or the attached session',
    () async {
      const raw = '# clashx-origin: local\nmode: rule\nrules: ["MATCH,DIRECT"]';
      Profile profile(String url) => Profile(
        id: 'one',
        name: 'one',
        rawYaml: raw,
        url: url,
        updatedAt: DateTime(2026),
      );
      final sources = <bool>[];
      handle = (call) async {
        if (call.method == 'getVpnState') return state;
        sources.add(call.arguments['localProfile'] as bool);
        return true;
      };
      final initial = AndroidCoreSession(
        api,
        mixedPort: 7890,
        settings: settings,
        lease: 'first',
        initial: AndroidRuntime(raw, profile('')),
      );
      await initial.start(() {});
      initial.detach();
      final core = open();
      await core.start();
      for (final active in [
        profile('https://example.org'),
        profile(''),
        null,
      ]) {
        await core.applyProfile(
          active,
          ProfileTransaction(
            candidate: () => raw,
            previous: () => fail('the service owns the previous snapshot'),
            commit: ([publish]) async =>
                publish!(const StagedProfile.service('candidate')),
          ),
        );
      }
      expect(sources, [true, false, true, false]);
      expect(calls.where((c) => c == 'startCore'), hasLength(1));
      core.dispose();
    },
  );

  testWidgets(
    'same YAML after attach does not restart VPN for a different package order',
    (tester) async {
      final core = open();
      await core.start();
      expect(session.rulesCurrent, isTrue);
      handle = (call) async {
        expect(call.method, 'applyConfig');
        expect(call.arguments['epoch'], 3);
        expect(call.arguments.containsKey('packages'), isFalse);
        return true;
      };
      const yaml = 'mode: rule';
      await core.applyProfile(
        null,
        ProfileTransaction(
          candidate: () => yaml,
          previous: () => yaml,
          commit: ([publish]) async =>
              publish!(const StagedProfile.service('test-catalog')),
        ),
      );
      await tester.pump();
      expect(calls, ['getVpnState', 'applyConfig']);
      expect(api.clears, 1);
      expect(core.vpnActive, isTrue);
      core.dispose();
    },
  );

  testWidgets(
    'revocation between save and refresh cannot re-enable; settings follow local fallback',
    (tester) async {
      final core = open();
      await core.start();
      expect(settings.proxyEnabled, isTrue);
      settings.perApp = PerAppRules(
        mode: 'whitelist',
        whitelist: ['a', 'b', 'c'],
      );
      state['epoch'] = 4;
      state['vpnActive'] = false;
      handle = (call) async {
        if (call.method == 'getVpnState') return state;
        expect(call.method, 'refreshRules');
        expect(call.arguments['epoch'], 3);
        expect(call.arguments['packages'], ['a', 'b', 'c']);
        expect(call.arguments.containsKey('enabled'), isFalse);
        throw PlatformException(code: 'revoked', message: 'revoked');
      };
      expect(await core.refreshPerAppRules(), isFalse);
      expect(await core.refreshPerAppRules(), isTrue);
      expect(calls, ['getVpnState', 'refreshRules', 'getVpnState']);
      expect(errors, ['revoked']);
      expect(core.running, isTrue);
      expect(core.vpnActive, isFalse);
      expect(settings.proxyEnabled, isFalse);
      expect(jsonDecode(storage.settingsSnapshot!)['proxyEnabled'], isFalse);
      core.dispose();
    },
  );

  testWidgets(
    'failed recovery is visible and never prompts on a stale preference',
    (tester) async {
      state['vpnActive'] = false;
      state['error'] = 'auto restore failed';
      settings.proxyEnabled = true;
      final core = open();
      await core.start();
      expect(errors, ['auto restore failed']);
      expect(core.running, isTrue);
      expect(core.vpnActive, isFalse);
      expect(settings.proxyEnabled, isFalse);
      expect(calls, ['getVpnState']);
      core.dispose();
    },
  );

  testWidgets(
    'a newer Android lease rejects the old staged catalog without rollback',
    (tester) async {
      final core = open();
      await core.start();
      handle = (call) async {
        expectSync(call.arguments['catalogPath'], 'pending');
        expectSync(call.arguments['lease'], isNot(state['lease']));
        throw PlatformException(code: 'session_superseded');
      };
      await expectLater(
        core.applyProfile(
          null,
          ProfileTransaction(
            candidate: () => 'mode: direct',
            previous: () =>
                fail('Flutter cannot restore a service-owned configuration'),
            commit: ([publish]) async {
              state['lease'] = 'second';
              await publish!(const StagedProfile.service('pending'));
              fail('unconfirmed catalog was published');
            },
          ),
        ),
        throwsA(isA<AndroidSessionSuperseded>()),
      );
      await tester.pump(const Duration(seconds: 15));
      expect(calls, ['getVpnState', 'applyConfig']);
      expect(launcher.opened, 1);
      expect(core.running, isFalse);
      core.dispose();
    },
  );

  testWidgets(
    'a superseded edit cannot roll back or reacquire the same endpoint',
    (tester) async {
      final core = open();
      await core.start();
      handle = (call) async {
        expect(call.arguments['lease'], 'first');
        throw PlatformException(code: 'session_superseded');
      };
      await expectLater(
        core.applyProfile(
          null,
          ProfileTransaction(
            candidate: () => 'mode: global',
            previous: () => 'mode: rule',
            commit: ([publish]) async {
              await publish!(const StagedProfile.service('test-catalog'));
              fail('rejected YAML must never be published');
            },
          ),
        ),
        throwsA(isA<AndroidSessionSuperseded>()),
      );
      await tester.pump(const Duration(minutes: 1));
      core.setForeground(false);
      core.setForeground(true);
      await tester.pump(const Duration(minutes: 1));
      expect(core.running, isFalse);
      expect(launcher.opened, 1);
      expect(calls, ['getVpnState', 'applyConfig']);
      core.dispose();
    },
  );
}
