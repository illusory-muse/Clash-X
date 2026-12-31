import 'dart:async';
import 'dart:convert';

import 'package:clashx/client/control_client.dart';
import 'package:clashx/client/runtime_snapshot.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/models/profile_catalog.dart';
import 'package:clashx/services/android_vpn.dart' show AndroidRuntime;
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/services/mihomo_stream_client.dart';
import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/android_core_session.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_lifecycle.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/core/desktop_proxy.dart';
import 'package:clashx/state/core/profile_transaction.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:clashx/theme/cx_theme.dart';
import 'package:clashx/ui/app_scope.dart';
import 'package:clashx/ui/shells/web_shell.dart';
import 'package:clashx/ui/views/logs/logs_view.dart';
import 'package:clashx/ui/views/control/control_view.dart';
import 'package:clashx/ui/views/profiles/profile_dialog.dart';
import 'package:clashx/ui/views/proxies/proxies_view.dart';
import 'package:clashx/ui/widgets/buttons.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter/material.dart'
    show
        Material,
        MaterialApp,
        CircularProgressIndicator,
        ValueKey,
        ListView,
        Scrollable,
        ScrollableState,
        Size,
        SizedBox,
        TextField;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

import 'support/memory_store.dart';

class _Storage extends MemoryStore {
  Completer<void>? loading;
  bool failWrites = false;
  Completer<void>? writing;

  @override
  Future<void> load() async => loading?.future;

  @override
  Future<void> replaceProfiles(
    String snapshot, [
    PublishStagedProfile? publish,
  ]) async {
    await _waitForWrite();
    await super.replaceProfiles(snapshot, publish);
  }

  @override
  Future<void> saveSettings(String snapshot) async {
    await _waitForWrite();
    await super.saveSettings(snapshot);
  }

  Future<void> _waitForWrite() async {
    if (failWrites) throw StateError('write failed');
    await writing?.future;
  }
}

class _AmbiguousStore extends MemoryStore {
  int loads = 0;
  bool unavailable = true;
  String? durable;

  @override
  Future<void> load() async {
    loads++;
    if (unavailable) throw StateError('storage unavailable');
    profileSnapshot = durable;
  }

  @override
  Future<void> replaceProfiles(
    String snapshot, [
    PublishStagedProfile? publish,
  ]) async {
    await publish!(
      StagedProfile('candidate', () async {
        durable = snapshot;
        throw ProfilePublicationUncertain();
      }),
    );
  }
}

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://127.0.0.1:5555', secret: '');

  Future<String> Function() version = () async => 'vTest';
  int closes = 0;
  int clears = 0;

  @override
  Future<void> clearConnections() async {
    clears++;
  }

  @override
  Future<ProviderRefreshResult> refreshProviders() async =>
      const ProviderRefreshResult();

  @override
  Future<String> getVersion() => version();

  Future<Map<String, dynamic>> Function() configs = () async => {};
  Future<void> Function(Map<String, dynamic>) patch = (_) async {};
  Future<void> Function(String) put = (_) async {};

  var host = RuntimeHost.desktop;
  var sequence = 0;
  String? observedRevision;
  bool recoveryRequired = false;

  @override
  Future<RuntimeSnapshot> getSnapshot() async {
    final revision = observedRevision ?? catalog.revision;
    final state = await configs();
    return RuntimeSnapshot(
      host: host,
      recoveryRequired: recoveryRequired,
      version: (sessionId: 'test', sequence: sequence),
      revision: revision,
      mode: state['mode'] as String? ?? 'rule',
      mixedPort: (state['mixed-port'] ?? info['mixedPort'] ?? 7890) as int,
      tunEnabled: state['tun']?['enable'] == true,
      unifiedDelay: state['unified-delay'] == true,
      lanIps: (info['lanIps'] as List?)?.cast<String>() ?? const [],
    );
  }

  @override
  Future<ControlState> sendCommand(Map<String, dynamic> data) async {
    if (data['sessionId'] != 'test' || data['expectedSequence'] != sequence) {
      throw StateError('command targeted a stale session or sequence');
    }
    if (data['payload'] case String yaml) {
      await put(yaml);
    } else {
      await patch({'mode': data['mode']});
    }
    return (
      version: (sessionId: 'test', sequence: ++sequence),
      lastOperation: (
        id: data['id'] as String,
        outcome: CommandOutcome.applied,
      ),
    );
  }

  ProfileCatalog catalog = const ProfileCatalog(
    revision: '0',
    activeProfileId: '',
    profiles: [],
  );
  final writes = <ProfileChange>[];
  String? liveRuntime;
  int diffs = 0;
  ApiException? diffError;
  Completer<bool>? pendingDiff;

  Completer<ProfileCatalog?>? pendingPoll;
  @override
  Future<ProfileCatalog?> getProfiles({String? revision}) async {
    if (revision != null && pendingPoll != null) return pendingPoll!.future;
    return revision == catalog.revision ? null : catalog;
  }

  @override
  Future<bool> runtimeDiff({
    required String revision,
    required String profileId,
    required String payload,
  }) async {
    diffs++;
    if (revision != catalog.revision) {
      throw ApiException('配置已更新', statusCode: 409);
    }
    if (diffError case final error?) throw error;
    if (pendingDiff case final pending?) return pending.future;
    return profileId == catalog.activeProfileId && payload == liveRuntime;
  }

  @override
  Future<String> putProfile(ProfileChange change, String? payload) async {
    if (change.revision != catalog.revision) {
      throw ApiException('配置已更新', statusCode: 409);
    }
    writes.add(change);
    if (payload != null) {
      await put(payload);
      liveRuntime = payload;
    }
    final updated = change.profile;
    final profiles = [
      if (updated != null && !catalog.profiles.any((p) => p.id == updated.id))
        updated,
      for (final p in catalog.profiles)
        if (change.deleteId != p.id)
          updated != null && p.id == updated.id ? updated : p,
    ];
    catalog = ProfileCatalog(
      revision: '${int.parse(change.revision) + 1}',
      activeProfileId: change.activeProfileId,
      profiles: profiles,
    );
    return catalog.revision;
  }

  @override
  Future<String> patchRuntime(
    Map<String, dynamic> data, {
    required String revision,
  }) async {
    if (revision != catalog.revision) {
      throw ApiException('配置已更新', statusCode: 409);
    }
    await patch(data);
    catalog = ProfileCatalog(
      revision: '${int.parse(revision) + 1}',
      activeProfileId: catalog.activeProfileId,
      profiles: catalog.profiles,
    );
    return catalog.revision;
  }

  Map<String, dynamic> info = {};
  Completer<ExitIpInfo>? pendingExit;
  final exitRoutes = <bool>[];
  int get exitChecks => exitRoutes.length;

  final proxies = <String, dynamic>{};
  final connections = <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> getProxies() async => proxies;

  Map<String, dynamic> providerProxies = {};

  @override
  Future<Map<String, dynamic>> getProviderProxies() async => providerProxies;

  @override
  Future<Map<String, dynamic>> getConnections() async {
    polls++;
    return connections;
  }

  int polls = 0;

  @override
  Future<ExitIpInfo> checkExitIp({bool direct = false}) async {
    exitRoutes.add(direct);
    if (pendingExit case final request?) return request.future;
    return ExitIpInfo(ip: '192.0.2.1', region: 'Test');
  }

  @override
  void close() {
    closes++;
    super.close();
  }
}

class _ProxyApi extends _Api {
  _ProxyApi() {
    proxies.addAll({
      'First': {'type': 'Vless'},
      'Old': {'type': 'Vmess'},
      'Group': {
        'type': 'Selector',
        'all': ['First', 'Old'],
        'now': 'First',
      },
    });
  }

  Completer<Map<String, dynamic>>? pendingProxies;
  final selections = <String>[];
  final selectionRevisions = <String?>[];
  Completer<void>? pendingSelection;

  @override
  Future<Map<String, dynamic>> getProxies() =>
      pendingProxies?.future ?? super.getProxies();

  @override
  Future<void> selectProxy(
    String group,
    String name, {
    String? revision,
  }) async {
    selections.add(name);
    selectionRevisions.add(revision);
    if (host == RuntimeHost.web && revision != catalog.revision) {
      throw ApiException('配置已更新', statusCode: 409);
    }
    await pendingSelection?.future;
  }
}

class _GroupConnectionApi extends _ProxyApi {
  @override
  Future<void> selectProxy(
    String group,
    String name, {
    String? revision,
  }) async {
    await super.selectProxy(group, name, revision: revision);
    final list = connections['connections'];
    if (list is List) {
      connections['connections'] = [
        for (final entry in list)
          if (entry is! Map ||
              entry['chains'] is! List ||
              !(entry['chains'] as List).contains(group))
            entry,
      ];
    }
  }
}

class _DelayApi extends _Api {
  final slow = Completer<int?>();
  final fast = Completer<int?>();
  bool _slowApplied = false;
  bool _fastApplied = false;
  bool canceled = false;
  Completer<void> _changed = Completer<void>();

  @override
  Future<ProbeJobSnapshot> startProbe(
    String group, {
    String url = '',
    int timeout = 6000,
  }) {
    slow.future.then((value) {
      _slowValue = value;
      _slowApplied = true;
      _notify();
    });
    fast.future.then((value) {
      _fastValue = value;
      _fastApplied = true;
      _notify();
    });
    return Future.value(_snapshot());
  }

  @override
  Future<ProbeJobSnapshot> getProbe(String id) async {
    if (!canceled && !(_slowApplied && _fastApplied)) {
      await _changed.future;
    }
    return _snapshot();
  }

  @override
  Future<void> cancelProbe(String id) async {
    canceled = true;
    _notify();
  }

  void _notify() {
    final current = _changed;
    if (!current.isCompleted) current.complete();
    _changed = Completer<void>();
  }

  ProbeJobSnapshot _snapshot() {
    // Read resolved values through a synchronous cache populated in then().
    final slowValue = _slowValue;
    final fastValue = _fastValue;
    return ProbeJobSnapshot(
      id: 'job',
      state: canceled
          ? 'canceled'
          : (_slowApplied && _fastApplied)
          ? 'done'
          : 'running',
      leaves: [
        ProbeLeafResult(
          name: 'slow',
          provider: '',
          kind: 'leaf',
          delay: _slowApplied && slowValue != null && slowValue > 0
              ? slowValue
              : 0,
          outcome: !_slowApplied
              ? 'pending'
              : (slowValue != null && slowValue > 0 ? 'ok' : 'failed'),
        ),
        ProbeLeafResult(
          name: 'fast',
          provider: 'P',
          kind: 'leaf',
          delay: _fastApplied && fastValue != null && fastValue > 0
              ? fastValue
              : 0,
          outcome: !_fastApplied
              ? 'pending'
              : (fastValue != null && fastValue > 0 ? 'ok' : 'failed'),
        ),
      ],
      groups: const [],
    );
  }

  int? _slowValue;
  int? _fastValue;
}

class _Streams extends MihomoStreamClient {
  int starts = 0;
  int stops = 0;
  @override
  void stop() {
    stops++;
  }

  Uri? networkUri;
  late void Function(Map<String, dynamic> event) traffic;
  void Function(Map<String, dynamic> event)? network;

  @override
  void start({
    required String secret,
    required Uri trafficUri,
    required Uri logsUri,
    required Uri networkUri,
    required void Function(Map<String, dynamic> event) onTraffic,
    required void Function(Map<String, dynamic> event) onLog,
    required void Function(Map<String, dynamic> event) onNetwork,
  }) {
    starts++;
    this.networkUri = networkUri;
    traffic = onTraffic;
    network = onNetwork;
  }
}

class _Session extends LocalCoreSession {
  _Session({super.mixedPort = 7890, super.configuredMixedPort, _Api? api})
    : super(api ?? _Api());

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
    return CoreStatus('vTest', mixedPort: mixedPort);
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
  final elevations = <bool>[];
  int get attempts => elevations.length;

  @override
  Future<CoreSession> prepare({
    required CoreTarget target,
    required AppSettings settings,
    required Profile? profile,
    required bool elevated,
  }) async {
    elevations.add(elevated);
    final session = sessions[attempts - 1];
    (session.api as _Api).host = RuntimeHost.values.byName(target.name);
    return session;
  }
}

Profile _webProfile(String id, String name, String path) => Profile(
  id: id,
  name: name,
  url: 'https://example.invalid/$path',
  rawYaml: 'rules: ["MATCH,DIRECT"]',
  updatedAt: DateTime(2026),
);

AppController _webController(
  _Api api, {
  MemoryStore? storage,
  _Streams? streams,
  Future<String> Function(String)? fetchSubscription,
}) {
  api.host = RuntimeHost.web;
  final controller = AppController(
    target: CoreTarget.web,
    launcher: _Launcher([WebCoreSession(api)]),
    storage: storage ?? MemoryStore(),
    streams: streams ?? _Streams(),
    fetchSubscription: fetchSubscription,
  );
  addTearDown(controller.dispose);
  return controller;
}

Future<void> _mountWeb(WidgetTester tester, AppController controller) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1040, 700);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildCxTheme(dark: false),
      home: AppScope(
        controller: controller,
        child: Material(child: WebShell(onOpenCommandPalette: () {})),
      ),
    ),
  );
  await tester.pump();
}

class _Harness {
  _Harness(this.target, List<CoreSession> sessions)
    : launcher = _Launcher(sessions) {
    store = SettingsStore(storage);
    core = CoreLifecycle(
      target: target,
      launcher: launcher,
      profile: () => null,
      onWebProfiles: (_) => fail('unexpected Web session'),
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
            if (enable) enabledPorts.add(port);
            if (!enable && failRestore) {
              throw StateError('proxy restore failed');
            }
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
  final enabledPorts = <int>[];
  Completer<void>? proxyRestore;
  bool failRestore = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('startup gate tracks core readiness, loss, retry and stop', (
    tester,
  ) async {
    final first = _Session();
    final second = _Session();
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([first, second]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    expect(c.showStartupScreen, isTrue);

    c.loaded = true;
    await c.startLocal();
    expect(c.running, isTrue);
    expect(c.showStartupScreen, isFalse);

    first.exit();
    await tester.pump();
    await tester.pump();
    expect(c.running, isFalse);
    expect(c.showStartupScreen, isTrue);
    expect(c.coreError, contains('意外退出'));

    second.starting = Completer<void>();
    final retry = c.reconnect();
    await tester.pump();
    expect(c.showStartupScreen, isTrue);
    second.starting!.complete();
    await retry;
    await tester.pump();
    expect(c.running, isTrue);
    expect(c.showStartupScreen, isFalse);

    await c.stopLocal();
    await tester.pump();
    expect(c.showStartupScreen, isTrue);
    expect(c.coreError, isNull);
    await c.shutdown();
  });

  testWidgets(
    'reset config clears only the active selection and restarts the core',
    (tester) async {
      final failed = _Session()..starting = Completer<void>();
      final next = _Session();
      final store = MemoryStore();
      final launcher = _Launcher([failed, next]);
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: launcher,
        storage: store,
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      c.loaded = true;
      c.profiles = [
        Profile(
          id: 'p',
          name: 'Bad',
          rawYaml: 'rules: ["MATCH,DIRECT"]',
          updatedAt: DateTime(2026),
        ),
      ];
      c.activeProfileId = 'p';
      final start = c.reconnect();
      await tester.pump();
      failed.starting!.completeError(
        CoreStartupRejected('invalid config', kind: CoreFailureKind.config),
      );
      await start;
      await tester.pump();
      expect(c.running, isFalse);
      expect(c.coreError, 'invalid config');
      expect(c.coreFailureKind, CoreFailureKind.config);
      expect(c.canCancelConfig, isTrue);
      expect(c.canRetryStartup, isTrue);
      await c.cancelConfig();
      await tester.pump();
      expect(c.running, isTrue);
      expect(c.showStartupScreen, isFalse);
      expect(c.activeProfileId, isEmpty);
      expect(c.activeProfileOrNull, isNull);
      expect(c.profiles.map((profile) => profile.id), ['p']);
      expect(c.canCancelConfig, isFalse);
      expect(launcher.attempts, 2);
      expect(store.profileSnapshot, contains('"activeProfileId":""'));
      expect(store.profileSnapshot, contains('"name":"Bad"'));
      await c.shutdown();
    },
  );

  testWidgets('generic startup failure retries without changing the profile', (
    tester,
  ) async {
    final failed = _Session()..starting = Completer<void>();
    final next = _Session();
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([failed, next]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    c.loaded = true;
    c.profiles = [
      Profile(
        id: 'p',
        name: 'Profile',
        rawYaml: 'rules: ["MATCH,DIRECT"]',
        updatedAt: DateTime(2026),
      ),
    ];
    c.activeProfileId = 'p';
    final start = c.reconnect();
    await tester.pump();
    failed.starting!.completeError(CoreStartupRejected('missing core'));
    await start;
    await tester.pump();
    expect(c.coreFailureKind, CoreFailureKind.environment);
    expect(c.canCancelConfig, isFalse);
    expect(c.canRetryStartup, isTrue);
    expect(c.startupErrorDescription, 'missing core');
    await c.retryStartup();
    await tester.pump();
    expect(c.running, isTrue);
    expect(c.activeProfileId, 'p');
    expect(c.canRetryStartup, isFalse);
    await c.shutdown();
  });

  testWidgets(
    'automatic retry keeps startup recovery hidden until core recovers',
    (tester) async {
      final first = _Session()..starting = Completer<void>();
      final second = _Session();
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: _Launcher([first, second]),
        storage: MemoryStore(),
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      c.loaded = true;
      c.profiles = [
        Profile(
          id: 'p',
          name: 'Profile',
          rawYaml: 'rules: ["MATCH,DIRECT"]',
          updatedAt: DateTime(2026),
        ),
      ];
      c.activeProfileId = 'p';
      final start = c.reconnect();
      await tester.pump();
      first.starting!.completeError(CoreException('offline'));
      await start;
      await tester.pump();
      expect(c.coreError, 'offline');
      expect(c.canCancelConfig, isFalse);
      expect(c.canRetryStartup, isFalse);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(c.running, isTrue);
      expect(c.canCancelConfig, isFalse);
      expect(c.canRetryStartup, isFalse);
      await c.shutdown();
    },
  );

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

  for (final quit in [false, true]) {
    test('dispose during ${quit ? 'shutdown' : 'stop'} is safe', () async {
      final c = AppController(
        target: CoreTarget.desktop,
        storage: MemoryStore(),
      );
      final stopping = quit ? c.shutdown() : c.stopLocal();
      c.dispose();
      await stopping;
    });
  }

  testWidgets('a late profile publication can finish after disposal', (
    tester,
  ) async {
    final storage = _Storage()..writing = Completer();
    final c = AppController(target: CoreTarget.desktop, storage: storage);
    final save = c.addLocalProfile(name: 'Local', content: 'rules: []');
    await tester.pump();
    c.dispose();
    storage.writing!.complete();
    await save;
    expect(storage.profileSnapshot, contains('Local'));
  });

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

  testWidgets('a hidden desktop still checks and recovers its process', (
    tester,
  ) async {
    final api = _Api();
    var checks = 0;
    api.version = () async => 'desktop ${++checks}';
    final desktop = _Session(api: api);
    final next = _Session();
    final h = _Harness(CoreTarget.desktop, [desktop, next]);
    await h.core.start();
    h.core.setForeground(false);
    await tester.pump(const Duration(seconds: 5));
    expect(checks, 1);
    desktop.exit();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(h.core.api, same(next.api));
    expect(next.starts, 1);
    await h.core.shutdown();
  });

  testWidgets(
    'desktop health failures preserve proxy ownership until the process exits',
    (tester) async {
      final api = _Api();
      final live = _Session(api: api);
      final next = _Session();
      final h = _Harness(CoreTarget.desktop, [live, next]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      api.version = () async => throw ApiException.timeout();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(seconds: 5));
      }
      expect(h.core.running, isTrue);
      expect(h.launcher.attempts, 1);
      expect(h.writes.map((entry) => entry.enabled), [true]);
      expect(live.stops, 0);
      live.exit();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(h.core.api, same(next.api));
      expect(h.writes.map((entry) => entry.enabled), [true, false, true]);
      await h.core.shutdown();
    },
  );

  testWidgets(
    'rapid repeated exits back off and an explicit stop cancels the pending recovery',
    (tester) async {
      final first = _Session();
      final second = _Session();
      final h = _Harness(CoreTarget.desktop, [first, second]);
      await h.core.start();
      first.exit();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(second.starts, 1);
      second.exit();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      expect(h.launcher.attempts, 2);
      await h.core.stop();
      await tester.pump(const Duration(seconds: 10));
      expect(h.launcher.attempts, 2);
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

  testWidgets(
    'failed elevated startup falls back once and TUN can be retried',
    (tester) async {
      final elevated = _Session()..starting = Completer<void>();
      final fallback = _Session();
      final h = _Harness(CoreTarget.desktop, [
        _Session(),
        elevated,
        fallback,
        _Session(),
      ]);
      await h.core.start();
      final toggle = h.core.setTun(true);
      await tester.pump();
      elevated.starting!.completeError(CoreStopped('内核已退出（退出码 64）'));
      await toggle;
      expect(elevated.stops, 1);
      expect(h.launcher.elevations, [false, true, false]);
      expect(h.core.api, same(fallback.api));
      expect(h.core.running, isTrue);
      expect(h.store.value.tunEnabled, isFalse);
      expect(h.store.value.proxyEnabled, isFalse);
      expect(h.errors.single, contains('退出码 64'));
      expect(h.writes, isEmpty);
      await h.core.setTun(true);
      expect(h.launcher.elevations, [false, true, false, true]);
      expect(h.store.value.tunEnabled, isTrue);
      expect(h.core.running, isTrue);
      await h.core.shutdown();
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
    expect(h.core.mixedPort, isNull);
    expect(failed.stops, 1);
    await h.core.start();
    expect(h.core.mixedPort, 40002);
    expect(h.launcher.attempts, 2);
    await h.core.shutdown();
  });

  testWidgets('a ready profile port is used for system proxy but never saved', (
    tester,
  ) async {
    final session = _Session(mixedPort: 3456, configuredMixedPort: 3456);
    final h = _Harness(CoreTarget.desktop, [session]);
    expect(h.core.mixedPort, isNull);
    h.storage.failWrites = true;
    await h.core.start();
    expect(h.core.running, isTrue);
    expect(h.core.mixedPort, 3456);
    expect(h.errors, isEmpty);
    expect(h.writes, isEmpty);
    h.storage.failWrites = false;
    await h.core.setSystemProxy(true);
    expect(h.enabledPorts, [3456]);
    expect(h.store.value.toJson(), isNot(contains('mixedPort')));
    await h.core.shutdown();
    expect(h.core.mixedPort, isNull);
  });

  for (final fallback in [7890, 40002]) {
    testWidgets(
      'unavailable profile port falls back to $fallback with a clear notice',
      (tester) async {
        final session = _Session(
          mixedPort: fallback,
          configuredMixedPort: 3456,
        );
        final h = _Harness(CoreTarget.desktop, [session]);
        await h.core.start();
        expect(h.core.running, isTrue);
        expect(h.core.mixedPort, fallback);
        expect(h.errors, ['配置中的端口 3456 不可用，已自动改用 $fallback']);
        await h.core.shutdown();
      },
    );
  }

  testWidgets('occupied app port without a profile port keeps its notice', (
    tester,
  ) async {
    final session = _Session(mixedPort: 40002);
    final h = _Harness(CoreTarget.desktop, [session]);
    await h.core.start();
    expect(h.core.mixedPort, 40002);
    expect(h.errors, ['本地端口 7890 已被占用，已自动改用 40002']);
    await h.core.shutdown();
  });

  testWidgets(
    'disabling TUN waits for a slow privileged core before starting the ordinary core',
    (tester) async {
      final elevated = _Session()..stopping = Completer<void>();
      final ordinary = _Session();
      final h = _Harness(CoreTarget.desktop, [elevated, ordinary]);
      h.store.value
        ..proxyEnabled = true
        ..tunEnabled = true;
      await h.core.start();
      final stopped = h.core.toggleMaster();
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(h.core.phase, CorePhase.stopping);
      expect(h.launcher.elevations, [true]);
      expect(ordinary.starts, 0);
      elevated.stopping!.complete();
      await stopped;
      expect(h.launcher.elevations, [true, false]);
      expect(h.core.running, isTrue);
      expect(h.store.value.proxyEnabled, isFalse);
      expect(h.store.value.tunEnabled, isFalse);
      expect(h.core.error, isNull);
      expect(h.errors, isEmpty);
      await h.core.shutdown();
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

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
    expect(h.core.phase, CorePhase.cleanupPending);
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

  testWidgets(
    'failed core close can be retried after the system proxy is restored',
    (tester) async {
      final session = _Session()..stopping = Completer();
      final h = _Harness(CoreTarget.desktop, [session]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      final closing = h.core.shutdown(fast: true);
      await tester.pump();
      session.stopping!.completeError(CoreException('close timeout'));
      await expectLater(closing, throwsA(isA<CoreException>()));
      expect(h.core.systemProxyMayBeActive, isFalse);
      expect(h.store.value.systemProxyEnabled, isTrue);
      expect(h.core.phase, CorePhase.cleanupPending);
      session.stopping = null;
      await h.core.shutdown(fast: true);
      expect(session.stops, 2);
      expect((session.api as _Api).closes, 1);
      expect(h.core.phase, CorePhase.closed);
      expect(h.launcher.attempts, 1);
    },
  );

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

  testWidgets('queued power commands keep their original direction', (
    tester,
  ) async {
    final h = _Harness(CoreTarget.desktop, [_Session()]);
    await h.core.start();
    await Future.wait([h.core.setSystemProxy(true), h.core.toggleMaster()]);
    expect(h.core.systemProxyActive, isTrue);
    expect(h.writes.map((w) => w.enabled), [true]);
    await h.core.shutdown();
  });

  testWidgets(
    'fast Windows shutdown disables proxy before a slow change notification finishes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final settings = SettingsStore(MemoryStore());
      settings.value = AppSettings(
        proxyEnabled: true,
        systemProxyEnabled: true,
      );
      final refresh = Completer<void>();
      final writes = <bool>[];
      final core = CoreLifecycle(
        target: CoreTarget.desktop,
        settings: settings,
        profile: () => null,
        onWebProfiles: (_) => fail('unexpected Web session'),
        onChanged: () {},
        onError: fail,
        launcher: _Launcher([_Session()]),
        writeProxy:
            ({
              required enable,
              required host,
              required port,
              fast = false,
            }) async {
              writes.add(enable);
              if (enable) await refresh.future;
            },
      );
      addTearDown(core.dispose);
      final start = core.start();
      await tester.pump();
      expect(writes, [true]);
      final exit = core.shutdown(fast: true);
      await tester.pump();
      expect(writes, [true, false]);
      expect(refresh.isCompleted, isFalse);
      await exit;
      refresh.complete();
      await start;
      expect(writes, [true, false]);
      expect(settings.value.systemProxyEnabled, isTrue);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('an unconfirmed desktop rollback retires the original session', (
    tester,
  ) async {
    final writes = <String>[];
    final api = _Api()
      ..put = (yaml) async {
        writes.add(yaml);
        if (yaml == 'old') throw ApiException('rejected', statusCode: 400);
      };
    final first = _Session(api: api);
    final replacement = _Session();
    final h = _Harness(CoreTarget.desktop, [first, replacement]);
    await h.core.start();
    final command = h.core.applyProfile(
      null,
      ProfileTransaction(
        candidate: () => 'new',
        previous: () => 'old',
        commit: ([publish]) => publish!(
          StagedProfile(
            'test-catalog',
            () async => throw StateError('disk full'),
          ),
        ),
      ),
    );
    await expectLater(command, throwsA(isA<RuntimeUncertain>()));
    expect(first.stops, 1);
    expect(h.core.running, isFalse);
    expect(writes, ['new', 'old']);
    await tester.pump(const Duration(seconds: 2));
    expect(h.core.api, same(replacement.api));
    await h.core.shutdown();
  });

  testWidgets(
    'unknown disk outcome stops automatic recovery until fresh load',
    (tester) async {
      final first = _Session();
      final launcher = _Launcher([first, _Session()]);
      final store = _AmbiguousStore();
      final c = AppController(
        storage: store,
        launcher: launcher,
        target: CoreTarget.desktop,
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      await c.startLocal();
      await expectLater(
        c.addLocalProfile(name: 'New', content: 'rules: []'),
        throwsA(isA<ProfilePublicationUncertain>()),
      );
      await tester.pump(const Duration(minutes: 2));
      expect(first.stops, 1);
      expect(c.activeProfileOrNull, isNull);
      expect(c.reloadRequired, isTrue);
      expect(c.showStartupScreen, isTrue);
      expect(launcher.attempts, 1);
      await c.reconnect();
      await tester.pump(const Duration(minutes: 2));
      expect(store.loads, 1);
      expect(launcher.attempts, 1);
      expect(c.running, isFalse);
      store.unavailable = false;
      await c.reconnect();
      expect(store.loads, 2);
      expect(c.activeProfileOrNull?.name, 'New');
      expect(launcher.attempts, 2);
      expect(c.running, isTrue);
      expect(c.reloadRequired, isFalse);
      await c.shutdown();
    },
  );

  for (final reason in ['write', 'process exit', 'snapshot']) {
    testWidgets(
      'proxy restore must finish before closing a session after $reason',
      (tester) async {
        final api = _Api()..patch = (_) async => throw ApiException.timeout();
        final first = _Session(api: api);
        final next = _Session();
        final h = _Harness(CoreTarget.desktop, [first, next]);
        await h.core.start();
        await h.core.setSystemProxy(true);
        expect(h.core.systemProxyActive, isTrue);
        h.failRestore = true;
        if (reason == 'write') {
          await h.core.setMode('global');
        } else if (reason == 'snapshot') {
          api.recoveryRequired = true;
          await expectLater(
            h.core.observeLocal(),
            throwsA(isA<RuntimeUncertain>()),
          );
        } else {
          first.exit();
        }
        await tester.pump(const Duration(minutes: 1));
        expect(h.core.phase, CorePhase.cleanupPending);
        expect(h.core.api, isNull);
        expect(h.core.systemProxyActive, isFalse);
        expect(h.core.proxyRestoreRequired, isTrue);
        expect(h.core.systemProxyMayBeActive, isTrue);
        expect(h.store.value.proxyEnabled, isTrue);
        expect(first.stops, 0);
        expect(first.closed, isFalse);
        expect(h.launcher.attempts, 1);
        await h.core.setMode('direct');
        expect(h.store.value.mode, 'rule');
        await h.core.start();
        expect(first.stops, 0);
        expect(h.launcher.attempts, 1);
        await expectLater(h.core.shutdown(), throwsStateError);
        expect(first.stops, 0);
        h.failRestore = false;
        if (reason == 'write') {
          await h.core.start();
          expect(h.core.api, same(next.api));
          expect(h.core.systemProxyActive, isTrue);
        } else {
          await h.core.stop();
          expect(h.store.value.proxyEnabled, isFalse);
          expect(h.core.cleanupPending, isFalse);
          expect(h.core.running, isFalse);
        }
        expect(first.stops, 1);
        expect(h.core.proxyRestoreRequired, isFalse);
        await h.core.shutdown();
      },
    );
  }

  testWidgets('a partial OS write offers cleanup without claiming takeover', (
    tester,
  ) async {
    final first = _Session();
    final api = first.api as _Api;
    bool refuse = true;
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([first]),
      storage: MemoryStore(),
      streams: _Streams(),
      writeProxy:
          ({
            required enable,
            required host,
            required port,
            fast = false,
          }) async {
            if (refuse) throw StateError('OS write rejected');
          },
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    await c.setSystemProxy(true);
    expect(c.running, isTrue);
    expect(c.systemProxyActive, isFalse);
    expect(c.systemProxyMayBeActive, isTrue);
    expect(c.proxyMasterOn, isFalse);
    expect(c.exitIpInfo, isNull);
    await c.addLocalProfile(
      name: 'Local',
      content: 'allow-lan: true\nbind-address: 192.0.2.17\nrules: []',
    );
    expect(api.sequence, 1);
    expect(c.profiles.single.name, 'Local');
    final probes = api.exitChecks;
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitChecks, probes);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCxTheme(dark: false),
        home: AppScope(
          controller: c,
          child: const Material(child: ControlView(isMobile: false)),
        ),
      ),
    );
    expect(find.text('还原代理'), findsOneWidget);
    expect(find.text('内核未运行'), findsNothing);
    refuse = false;
    await tester.tap(find.text('还原代理'));
    await tester.pump();
    expect(c.systemProxyMayBeActive, isFalse);
    expect(c.recoveryNotice, isNull);
    expect(c.running, isTrue);
    expect(first.stops, 0);
    await c.shutdown();
  });

  testWidgets('a mode change retires old probes and resumes one health watch', (
    tester,
  ) async {
    final probe = Completer<String>();
    final patch = Completer<void>();
    var checks = 0;
    final api = _Api();
    api.version = () async => ++checks == 1 ? probe.future : 'healthy';
    api.patch = (_) => patch.future;
    final h = _Harness(CoreTarget.desktop, [_Session(api: api)]);
    await h.core.start();
    await tester.pump(const Duration(seconds: 5));
    expect(checks, 1);
    final changing = h.core.setMode('global');
    await tester.pump();
    probe.completeError(CoreStopped('stale probe'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(h.core.phase, CorePhase.reconfiguring);
    expect(checks, 1);

    patch.complete();
    await changing;
    await tester.pump(const Duration(seconds: 5));
    expect(checks, 2);
    expect(h.core.version, 'healthy');
    expect(h.core.api, same(api));
    expect(h.core.phase, CorePhase.running);
    await h.core.shutdown();
  });

  testWidgets('stop cancels recovery after an ambiguous mode change', (
    tester,
  ) async {
    final api = _Api()..patch = (_) async => throw ApiException.timeout();
    final first = _Session(api: api);
    final h = _Harness(CoreTarget.desktop, [first]);
    await h.core.start();
    await h.core.setMode('global');
    expect(h.store.value.mode, 'rule');
    expect(h.core.running, isFalse);
    await h.core.stop();
    await tester.pump(const Duration(seconds: 10));
    expect(h.launcher.attempts, 1);
    expect(first.stops, 1);
  });

  testWidgets(
    'an unresolved command cannot turn a queued apply into an offline save',
    (tester) async {
      final api = _Api()..patch = (_) async => throw ApiException.timeout();
      final h = _Harness(CoreTarget.desktop, [_Session(api: api)]);
      await h.core.start();
      final mode = h.core.setMode('direct');
      final queued = h.core.applyProfile(
        null,
        ProfileTransaction(
          candidate: () => fail('obsolete profile reached the runtime'),
          previous: () => fail('no rollback is needed'),
          commit: ([publish]) async => fail('obsolete profile saved offline'),
        ),
      );
      await expectLater(queued, throwsA(isA<CoreStopped>()));
      await mode;
      expect(h.core.running, isFalse);
      await h.core.stop();
    },
  );

  testWidgets('quit cannot interrupt profile application or its rollback', (
    tester,
  ) async {
    final apply = Completer<void>();
    final rollback = Completer<void>();
    final writes = <String>[];
    final api = _Api()
      ..put = (yaml) {
        writes.add(yaml);
        return yaml == 'next' ? apply.future : rollback.future;
      };
    final session = _Session(api: api);
    final h = _Harness(CoreTarget.desktop, [session]);
    await h.core.start();
    await h.core.setSystemProxy(true);
    final change = h.core.applyProfile(
      null,
      ProfileTransaction(
        candidate: () => 'next',
        previous: () => 'old',
        commit: ([publish]) => publish!(
          StagedProfile(
            'test-catalog',
            () async => throw StateError('disk full'),
          ),
        ),
      ),
    );
    await tester.pump();
    for (final expected in [
      ['next'],
      ['next', 'old'],
    ]) {
      expect(writes, expected);
      await expectLater(
        h.core.shutdown(fast: true),
        throwsA(isA<CoreException>()),
      );
      expect(session.closed, isFalse);
      expect(h.writes.map((w) => w.enabled), [true]);
      if (!apply.isCompleted) apply.complete();
      await tester.pump();
    }
    rollback.complete();
    await expectLater(change, throwsStateError);
    expect(h.core.phase, CorePhase.running);
    await h.core.shutdown();
    expect(session.stops, 1);
    expect(h.writes.map((w) => w.enabled), [true, false]);
  });

  testWidgets(
    'desktop dispose lets a committed runtime roll back before closing',
    (tester) async {
      final disk = Completer<void>();
      final puts = <String>[];
      final api = _Api()..put = (value) async => puts.add(value);
      final session = _Session(api: api);
      final h = _Harness(CoreTarget.desktop, [session]);
      await h.core.start();
      final saving = h.core.applyProfile(
        null,
        ProfileTransaction(
          candidate: () => 'next',
          previous: () => 'previous',
          commit: ([publish]) =>
              publish!(StagedProfile('test-catalog', () => disk.future)),
        ),
      );
      await tester.pump();
      h.core.dispose();
      await tester.pump();
      expect(session.closed, isFalse);
      disk.completeError(StateError('disk full'));
      await expectLater(saving, throwsStateError);
      await tester.pump();
      expect(puts, ['next', 'previous']);
      expect(session.stops, 1);
      expect(h.core.closed, isTrue);
    },
  );

  testWidgets(
    'an exit timeout reconciles a late OS release before the next power action',
    (tester) async {
      final live = _Session();
      final h = _Harness(CoreTarget.desktop, [live]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      h.proxyRestore = Completer();
      final failure = expectLater(
        h.core.shutdown(),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump(const Duration(seconds: 5));
      await failure;
      expect(h.core.proxyRestoreRequired, isTrue);
      expect(h.core.running, isTrue);
      final notifications = h.phases.length;
      h.proxyRestore!.complete();
      await tester.pump();
      expect(h.phases.length, greaterThan(notifications));
      expect(h.core.proxyRestoreRequired, isFalse);
      expect(h.core.systemProxyActive, isFalse);
      expect(h.store.value.proxyEnabled, isTrue);
      await h.core.toggleMaster();
      expect(h.core.systemProxyActive, isTrue);
      expect(h.writes.map((w) => w.enabled), [true, false, true]);
      await h.core.shutdown();
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets('proxy restoration is reversible and fences queued mutations', (
    tester,
  ) async {
    final session = _Session();
    final h = _Harness(CoreTarget.desktop, [session]);
    await h.core.start();
    await h.core.setSystemProxy(true);
    h.proxyRestore = Completer();
    final exit = h.core.shutdown();
    await tester.pump();
    expect(h.core.closed, isFalse);
    expect(h.core.busy, isTrue);
    expect(h.core.api, same(session.api));
    await h.core.setMode('global');
    await h.core.start();
    await expectLater(
      h.core.applyProfile(
        null,
        ProfileTransaction(
          candidate: () => fail('no new transaction during shutdown'),
          previous: () => fail('no rollback needed'),
          commit: ([publish]) async => fail('no new commit during shutdown'),
        ),
      ),
      throwsA(isA<CoreStopped>()),
    );
    h.proxyRestore!.completeError(StateError('restore refused'));
    await expectLater(exit, throwsStateError);
    expect(h.store.value.mode, 'rule');
    expect(h.core.api, same(session.api));
    expect(h.core.phase, CorePhase.running);
    expect(session.stops, 0);
    await h.core.setMode('global');
    expect(h.store.value.mode, 'global');
    h.proxyRestore = null;
    await h.core.shutdown();
    expect(h.core.closed, isTrue);
  });

  testWidgets(
    'failed shutdown proxy restore keeps the core alive for a safe retry',
    (tester) async {
      final session = _Session();
      final h = _Harness(CoreTarget.desktop, [session]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      h.failRestore = true;
      await expectLater(h.core.shutdown(), throwsA(isA<StateError>()));
      expect(session.stops, 0);
      expect(h.core.running, isTrue);
      expect(h.core.phase, CorePhase.running);
      expect(h.store.value.proxyEnabled, isTrue);
      expect(h.core.systemProxyMayBeActive, isTrue);
      h.failRestore = false;
      await h.core.shutdown();
      expect(session.stops, 1);
      expect(h.writes.last.enabled, isFalse);
      expect(h.core.running, isFalse);
    },
  );

  testWidgets(
    'failed proxy disable aborts stop instead of stranding the OS proxy',
    (tester) async {
      final session = _Session();
      final h = _Harness(CoreTarget.desktop, [session]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      h.failRestore = true;
      await h.core.stop();
      expect(session.stops, 0);
      expect(h.core.running, isTrue);
      expect(h.store.value.proxyEnabled, isTrue);
      expect(h.errors.last, contains('proxy restore failed'));
      h.failRestore = false;
      await h.core.stop();
      expect(session.stops, 1);
      expect(h.core.running, isFalse);
      expect(h.store.value.proxyEnabled, isFalse);
    },
  );

  test(
    'successful exit restore clears active state without changing preference',
    () async {
      final settings = AppSettings(
        systemProxyEnabled: true,
        resumeSystemProxyEnabled: true,
        proxyEnabled: true,
      );
      final writes = <bool>[];
      final proxy = DesktopProxy(
        () => settings,
        activePort: () => 7890,
        write:
            ({
              required enable,
              required host,
              required port,
              fast = false,
            }) async {
              writes.add(enable);
            },
      );
      expect(proxy.mayBeActive, isFalse);
      await proxy.restoreAfterStart();
      expect(proxy.mayBeActive, isTrue);
      await proxy.restoreOnExit(fast: true);
      expect(writes, [true, false]);
      expect(settings.systemProxyEnabled, isTrue);
      expect(proxy.mayBeActive, isFalse);
    },
  );

  test('partial proxy enable is rolled back and tracked for exit', () async {
    final settings = AppSettings();
    final writes = <bool>[];
    var failDisable = true;
    final proxy = DesktopProxy(
      () => settings,
      activePort: () => 7890,
      write:
          ({
            required enable,
            required host,
            required port,
            fast = false,
          }) async {
            writes.add(enable);
            if (enable || failDisable) throw StateError('partial write');
          },
    );
    await expectLater(proxy.setSystemProxy(true), throwsA(isA<StateError>()));
    expect(writes, [true, false]);
    expect(proxy.mayBeActive, isTrue);
    failDisable = false;
    await proxy.restoreOnExit(fast: true);
    expect(writes.last, isFalse);
    expect(proxy.mayBeActive, isFalse);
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
    debugDefaultTargetPlatformOverride = null;
  });

  test('fast shutdown shortens both stage budgets only on Windows', () {
    for (final (platform, fast, proxyMs, coreMs) in [
      (TargetPlatform.windows, true, 900, 900),
      (TargetPlatform.windows, false, 4000, 3000),
      (TargetPlatform.linux, true, 4000, 3000),
      (TargetPlatform.macOS, true, 20000, 22000),
    ]) {
      final policy = ShutdownPolicy(fast: fast, platform: platform);
      expect(policy.fast, fast && platform == TargetPlatform.windows);
      expect(policy.proxyTimeout, Duration(milliseconds: proxyMs));
      expect(policy.coreTimeout, Duration(milliseconds: coreMs));
    }
  });

  testWidgets(
    'hosted loss retries automatically after the server becomes unreachable',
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
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(c.coreError, isNull);
      expect(c.running, isTrue);
      expect(old.closes, 1);
      expect(launcher.attempts, 2);
      await c.shutdown();
    },
  );

  for (final target in [CoreTarget.desktop, CoreTarget.web]) {
    testWidgets(
      '$target observes routing without changing launch preferences',
      (tester) async {
        final api = _Api()
          ..configs = () async => {
            'mode': 'global',
            'tun': {'enable': true},
          };
        final storage = MemoryStore();
        final c = target == CoreTarget.web
            ? _webController(api, storage: storage)
            : AppController(
                target: target,
                storage: storage,
                streams: _Streams(),
                launcher: _Launcher([_Session(api: api)]),
              );
        if (!c.isWeb) addTearDown(c.dispose);
        c.profiles = [
          Profile(
            id: 'source',
            name: 'Live',
            rawYaml: 'rules: []',
            updatedAt: DateTime(2026),
          ),
        ];
        if (c.isWeb) {
          api.catalog = ProfileCatalog(
            revision: '0',
            activeProfileId: 'source',
            profiles: c.profiles,
          );
        }
        await c.reconnect();
        await tester.pump();
        expect(c.routingMode, 'global');
        expect(c.tunActive, isTrue);
        expect(c.settings.mode, 'rule');
        expect(c.settings.tunEnabled, isFalse);
        expect(storage.settingsSnapshot, isNull);
        c.previewProfile('source');
        final yaml = tryParseYamlMap(c.editorSession!.initialText)!;
        expect(yaml['mode'], 'global');
        expect(yaml['tun']['enable'], isTrue);
        c.toggleTheme();
        await c.pendingSettings;
        final saved = jsonDecode(storage.settingsSnapshot!);
        expect(saved['darkMode'], isTrue);
        expect(saved['mode'], 'rule');
        expect(saved['tunEnabled'], isFalse);
        await c.shutdown();
      },
    );
  }

  testWidgets(
    'a stored takeover request cannot prove that traffic is proxied',
    (tester) async {
      final first = _Session();
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: _Launcher([first]),
        storage: MemoryStore(),
        streams: _Streams(),
        writeProxy:
            ({
              required enable,
              required host,
              required port,
              fast = false,
            }) async {},
      )..settings = AppSettings(proxyEnabled: true, systemProxyEnabled: true);
      addTearDown(c.dispose);
      expect(c.proxyMasterOn, isFalse);
      await c.startLocal();
      expect(c.systemProxyActive, isTrue);
      expect(c.proxyMasterOn, isTrue);
      first.exit();
      await tester.pump();
      expect(c.proxyMasterOn, isFalse);
      expect(c.systemProxyActive, isFalse);
      expect(c.settings.proxyEnabled, isTrue);
      expect(c.powerAction, '取消代理恢复');
      await c.shutdown();
    },
  );

  testWidgets('an old bootstrap response cannot replace a queued mode change', (
    tester,
  ) async {
    final startup = Completer<void>();
    final read = Completer<Map<String, dynamic>>();
    final write = Completer<void>();
    final session = _Session()..starting = startup;
    final api = session.api as _Api;
    final storage = MemoryStore();
    api.configs = () => read.future;
    Map<String, dynamic>? submitted;
    api.patch = (data) {
      submitted = data;
      return write.future;
    };
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([session]),
      storage: storage,
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    final ready = c.reconnect();
    await tester.pump();
    final change = c.setMode('direct');
    startup.complete();
    await ready;
    await tester.pump();
    read.complete({'mode': 'rule'});
    await tester.pump();
    expect(submitted, {'mode': 'direct'});
    write.complete();
    await change;
    expect(c.routingMode, 'direct');
    expect(c.settings.mode, 'direct');
    expect(jsonDecode(storage.settingsSnapshot!)['mode'], 'direct');
    await c.shutdown();
  });

  testWidgets(
    'mode changes close connections only after the runtime confirms them',
    (tester) async {
      final api = _Api();
      final session = _Session(api: api);
      final h = _Harness(CoreTarget.desktop, [session]);
      await h.core.start();
      await h.core.setMode('rule');
      expect(api.clears, 0);
      api.patch = (_) async => throw ApiException('rejected', statusCode: 400);
      await h.core.setMode('global');
      expect(api.clears, 0);
      api.patch = (_) async {};
      await h.core.setMode('direct');
      expect(api.clears, 1);
      expect(h.core.running, isTrue);
      await h.core.shutdown();
    },
  );

  testWidgets('unrelated saves never persist an unconfirmed mode', (
    tester,
  ) async {
    final storage = MemoryStore();
    final api = _Api();
    final write = Completer<void>();
    api.patch = (_) => write.future;
    final c = _webController(api, storage: storage);
    await c.connectWeb();
    final change = c.setMode('direct');
    await tester.pump();
    c.toggleTheme();
    await tester.pump();
    write.completeError(ApiException('mode rejected'));
    await change;
    final restored = SettingsStore(storage)..load();
    expect(restored.value.darkMode, isTrue);
    expect(restored.value.mode, 'rule');
    expect(c.routingMode, 'rule');
    expect(c.toastNotifier.value!.message, 'mode rejected');
    await c.shutdown();
  });

  testWidgets('manual exit check replaces a scheduled check', (tester) async {
    final api = _ProxyApi()
      ..configs = () async => {
        'tun': {'enable': true},
      };
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    await c.selectNode('Old');
    await c.checkExitIp();
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitRoutes, [false, false]);
    await c.shutdown();
  });

  testWidgets('switching nodes retires a slow exit result and probes once', (
    tester,
  ) async {
    final api = _ProxyApi()
      ..configs = () async => {
        'tun': {'enable': true},
      };
    final pending = api.pendingExit = Completer<ExitIpInfo>();
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    await c.selectNode('Old');
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitChecks, 1);
    api.pendingExit = null;
    pending.complete(ExitIpInfo(ip: '192.0.2.2', region: 'Old'));
    await tester.pump();
    expect(c.exitIpInfo?.ip, isNot('192.0.2.2'));
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitChecks, 2);
    expect(c.exitIpInfo?.ip, '192.0.2.1');
    await c.shutdown();
  });

  testWidgets(
    'desktop TUN restart probes once and ignores unchanged switches',
    (tester) async {
      final first = _Api();
      final next = _Api()
        ..configs = () async => {
          'tun': {'enable': true},
        };
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: _Launcher([_Session(api: first), _Session(api: next)]),
        storage: MemoryStore(),
        streams: _Streams(),
        writeProxy:
            ({
              required enable,
              required host,
              required port,
              fast = false,
            }) async {},
      );
      addTearDown(c.dispose);
      await c.startLocal();
      await tester.pump();
      await c.setTun(true);
      await tester.pump(const Duration(seconds: 1));
      expect(first.exitRoutes, [true]);
      expect(next.exitRoutes, [false]);
      await c.setTun(true);
      await c.setSystemProxy(true);
      await tester.pump(const Duration(seconds: 1));
      expect(next.exitRoutes, [false]);
      await c.shutdown();
    },
  );

  testWidgets('Web exit checks follow confirmed TUN, including other tabs', (
    tester,
  ) async {
    final api = _ProxyApi();
    var tun = false;
    api.configs = () async => {
      'tun': {'enable': tun},
    };
    api.patch = (data) async => tun = data['tun']['enable'] as bool;
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    expect(api.exitRoutes, [true]);
    await c.checkExitIp();
    expect(api.exitRoutes, [true, true]);
    await c.selectNode('Old');
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitChecks, 2);

    await c.setTun(true);
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitRoutes, [true, true, false]);
    await c.checkExitIp();
    expect(api.exitRoutes.last, isFalse);

    tun = false;
    api.catalog = const ProfileCatalog(
      revision: '2',
      activeProfileId: '',
      profiles: [],
    );
    await tester.pump(const Duration(seconds: 2));
    expect(c.tunActive, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(api.exitRoutes, [true, true, false, false, true]);
    await c.shutdown();
  });

  testWidgets(
    'a Web profile change waits for the confirmed route before probing',
    (tester) async {
      final api = _ProxyApi();
      final pending = Completer<Map<String, dynamic>>();
      const live = {
        'tun': {'enable': true},
      };
      api.configs = () async =>
          api.catalog.revision == '0' ? live : pending.future;
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      expect(api.exitRoutes, [false]);
      final nodes = api.pendingProxies = Completer<Map<String, dynamic>>();
      await c.addLocalProfile(name: 'new', content: 'rules: []');
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitChecks, 1);
      pending.complete(live);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [false, false]);
      nodes.complete(api.proxies);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitChecks, 2);
      await c.shutdown();
    },
  );

  testWidgets(
    'a remote profile and TUN change share one probe despite slow nodes',
    (tester) async {
      final api = _ProxyApi();
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      final nodes = api.pendingProxies = Completer<Map<String, dynamic>>();
      api.configs = () async => {
        'tun': {'enable': true},
      };
      api.catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'new',
        profiles: [
          Profile(
            id: 'new',
            name: 'New',
            rawYaml: 'rules: []',
            updatedAt: DateTime(2026),
          ),
        ],
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true, false]);
      expect(c.proxyGroups, isEmpty);
      api.info = {
        'lanIps': ['192.0.2.7'],
      };
      await c.fetchConfigs();
      expect(c.lanIp, '192.0.2.7');
      nodes.complete(api.proxies);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true, false]);
      await c.shutdown();
    },
  );

  testWidgets(
    'Web skips metadata edits but refreshes a changed profile source',
    (tester) async {
      ProfileCatalog catalog(String revision, String name, {String url = ''}) =>
          ProfileCatalog(
            revision: revision,
            activeProfileId: 'id',
            profiles: [
              Profile(
                id: 'id',
                name: name,
                url: url,
                rawYaml: 'rules: []',
                updatedAt: DateTime(2026),
              ),
            ],
          );
      final api = _ProxyApi()
        ..catalog = catalog('1', 'Local')
        ..configs = () async => {
          'tun': {'enable': true},
        };
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      api.catalog = catalog('2', 'Renamed');
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 1));
      expect(c.activeProfile.name, 'Renamed');
      expect(api.exitChecks, 1);
      api.catalog = catalog('3', 'Renamed', url: 'https://example.invalid/sub');
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(c.proxyList.ready, isTrue);
      expect(api.exitRoutes, [false, false]);
      await c.shutdown();
    },
  );

  testWidgets(
    'Web TUN response synchronizes the routing mode before applying a profile',
    (tester) async {
      final api = _Api();
      final first = Completer<Map<String, dynamic>>();
      var reads = 0;
      api.configs = () async {
        if (++reads == 1) return first.future;
        return {
          'mode': 'global',
          'mixed-port': 7880,
          'tun': {'enable': true},
        };
      };
      final payloads = <String>[];
      api.put = (yaml) async => payloads.add(yaml);
      final c = _webController(api);
      await c.connectWeb();
      expect(reads, 1);
      expect(c.canCheckExit, isFalse);
      await c.checkExitIp();
      expect(api.exitRoutes, isEmpty);
      await c.setTun(true);
      first.complete({
        'mode': 'rule',
        'tun': {'enable': false},
      });
      await tester.pump();
      expect(c.routingMode, 'global');
      expect(c.mixedPort, 7880);
      expect(c.tunActive, isTrue);
      await c.addLocalProfile(name: 'test', content: 'rules: []');
      final applied = tryParseYamlMap(payloads.single)!;
      expect(applied['mode'], 'global');
      expect(applied['mixed-port'], 7880);
      await c.shutdown();
    },
  );

  testWidgets(
    'Web preview and reload keep a disabled mixed listener disabled',
    (tester) async {
      final api = _Api();
      api.configs = () async => {'mixed-port': 0};
      final payloads = <String>[];
      api.put = (yaml) async => payloads.add(yaml);
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      await c.addLocalProfile(name: 'test', content: 'rules: []');
      expect(tryParseYamlMap(payloads.single)!['mixed-port'], 0);
      c.previewProfile(c.activeProfileId);
      expect(tryParseYamlMap(c.editorSession!.initialText)!['mixed-port'], 0);
      await c.shutdown();
    },
  );

  testWidgets(
    'desktop startup follows profile delay mode until core confirms it',
    (tester) async {
      final pending = Completer<Map<String, dynamic>>();
      final api = _Api()..configs = () => pending.future;
      final session = _Session(api: api);
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: _Launcher([session]),
        storage: MemoryStore(),
        streams: _Streams(),
      );
      c.profiles = [
        Profile(
          id: 'p',
          name: 'Unified',
          rawYaml: 'unified-delay: true\nrules: ["MATCH,DIRECT"]',
          updatedAt: DateTime(2026),
        ),
      ];
      c.activeProfileId = 'p';
      addTearDown(c.dispose);
      await c.reconnect();
      expect(c.running, isTrue);
      expect(c.unifiedDelay, isTrue);
      pending.complete({'mixed-port': 7890, 'unified-delay': false});
      await tester.pump();
      expect(c.unifiedDelay, isFalse);
      await c.shutdown();
      expect(c.unifiedDelay, isFalse);
    },
  );

  testWidgets(
    'active preview shows the live port while inactive previews use the app default',
    (tester) async {
      final session = _Session(mixedPort: 40002, configuredMixedPort: 3456);
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: _Launcher([session]),
        storage: MemoryStore(),
        streams: _Streams(),
      );
      c.profiles = [
        Profile(
          id: 'active',
          name: 'Active',
          rawYaml: 'mixed-port: 3456\nrules: ["MATCH,DIRECT"]',
          updatedAt: DateTime(2026),
        ),
        Profile(
          id: 'other',
          name: 'Other',
          rawYaml: 'mixed-port: 3457\nrules: ["MATCH,DIRECT"]',
          updatedAt: DateTime(2026),
        ),
      ];
      c.activeProfileId = 'active';
      addTearDown(c.dispose);
      await c.reconnect();
      expect(c.mixedPort, 40002);
      expect(c.settings.toJson(), isNot(contains('mixedPort')));
      c.previewProfile('active');
      expect(
        tryParseYamlMap(c.editorSession!.initialText)!['mixed-port'],
        40002,
      );
      c.closeEditor();
      c.previewProfile('other');
      expect(
        tryParseYamlMap(c.editorSession!.initialText)!['mixed-port'],
        7890,
      );
      await c.shutdown();
    },
  );

  testWidgets('core configs drive the effective unified-delay mode', (
    tester,
  ) async {
    final api = _Api();
    api.configs = () async => {'mixed-port': 7890, 'unified-delay': true};
    final c = _webController(api);
    await c.connectWeb();
    await c.fetchConfigs();
    expect(c.unifiedDelay, isTrue);
    api.configs = () async => {'mixed-port': 7890, 'unified-delay': false};
    await c.fetchConfigs();
    expect(c.unifiedDelay, isFalse);
    api.configs = () async => {'mixed-port': 7890, 'unified-delay': true};
    await c.fetchConfigs();
    expect(c.unifiedDelay, isTrue);
    await c.shutdown();
    expect(c.unifiedDelay, isFalse);
  });

  testWidgets('node, mode and profile switches drop stale connections', (
    tester,
  ) async {
    final first = Profile(
      id: 'first',
      name: 'First',
      rawYaml: 'rules: []',
      updatedAt: DateTime(2026),
    );
    final second = Profile(
      id: 'second',
      name: 'Second',
      rawYaml: 'rules: []',
      updatedAt: DateTime(2026),
    );
    final api = _GroupConnectionApi()
      ..catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'first',
        profiles: [first, second],
      );
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    api.connections['connections'] = [
      {
        'id': 'group',
        'chains': ['First', 'Group'],
      },
      {
        'id': 'other',
        'chains': ['Other', 'OtherGroup'],
      },
    ];
    await c.fetchConnections();
    expect(c.connections.count.value, 2);
    await c.selectNode('Old');
    await tester.pump();
    expect(c.connections.visible.map((item) => item.id), ['other']);

    api.connections['connections'] = [
      {
        'id': 'mode',
        'chains': ['First', 'Group'],
      },
    ];
    await c.fetchConnections();
    api.patch = (data) async {
      if (data['mode'] case final String mode) {
        api.configs = () async => {'mode': mode};
        api.connections['connections'] = [];
      }
    };
    await c.setMode('global');
    await tester.pump();
    expect(c.routingMode, 'global');
    expect(c.connections.visible, isEmpty);

    api.connections['connections'] = [
      {
        'id': 'profile',
        'chains': ['DIRECT'],
      },
    ];
    await c.fetchConnections();
    expect(c.connections.count.value, 1);
    api.put = (_) async {
      api.connections['connections'] = [];
    };
    await c.selectProfile('second');
    await tester.pump();
    expect(c.activeProfileId, 'second');
    expect(c.connections.visible, isEmpty);
    await c.shutdown();
  });

  testWidgets(
    'Web active profile reuses live runtime after subscription update without loading',
    (tester) async {
      const updatedYaml = 'rules: ["MATCH,REJECT"]';
      final profile = Profile(
        id: 'server',
        name: 'NAS',
        url: 'https://example.invalid/sub',
        rawYaml: 'rules: ["MATCH,DIRECT"]',
        updatedAt: DateTime(2026),
      );
      final api = _Api()
        ..catalog = ProfileCatalog(
          revision: '1',
          activeProfileId: 'server',
          profiles: [profile],
        );
      final c = _webController(
        api,
        fetchSubscription: (_) async => updatedYaml,
      );
      await c.initialize();
      await c.saveSubscription(profile);
      expect(api.writes, hasLength(1));
      expect(api.writes.single.apply, isTrue);
      final switches = <String?>[];
      c.addListener(() => switches.add(c.switchingProfileId));
      final writes = api.writes.length;
      await c.selectProfile('server');
      expect(api.diffs, 1);
      expect(api.writes, hasLength(writes));
      expect(switches.where((id) => id != null), isEmpty);
      await c.shutdown();
    },
  );

  testWidgets('Web active profile diff 401 returns to login without loading', (
    tester,
  ) async {
    final profile = Profile(
      id: 'server',
      name: 'NAS',
      rawYaml: 'rules: ["MATCH,DIRECT"]',
      updatedAt: DateTime(2026),
    );
    final api = _Api()
      ..catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'server',
        profiles: [profile],
      );
    final c = _webController(api);
    await c.initialize();
    api.diffError = ApiException('expired', statusCode: 401);
    final switches = <String?>[];
    c.addListener(() => switches.add(c.switchingProfileId));
    await c.selectProfile('server');
    await tester.pump(const Duration(seconds: 20));
    expect(c.webNeedsLogin, isTrue);
    expect(switches.where((id) => id != null), isEmpty);
    expect(api.writes, isEmpty);
    await c.shutdown();
  });

  testWidgets(
    'Web active profile shows loading and applies when live runtime differs',
    (tester) async {
      final profile = Profile(
        id: 'server',
        name: 'NAS',
        rawYaml: 'rules: ["MATCH,DIRECT"]',
        updatedAt: DateTime(2026),
      );
      final api = _Api()
        ..catalog = ProfileCatalog(
          revision: '1',
          activeProfileId: 'server',
          profiles: [profile],
        )
        ..liveRuntime = 'rules: ["MATCH,REJECT"]';
      final c = _webController(api);
      await c.initialize();
      final switches = <String?>[];
      c.addListener(() => switches.add(c.switchingProfileId));
      final pending = Completer<void>();
      api.put = (_) => pending.future;
      final selecting = c.selectProfile('server');
      for (var i = 0; i < 20 && c.switchingProfileId == null; i++) {
        await tester.pump();
      }
      try {
        expect(c.switchingProfileId, 'server');
        expect(switches, contains('server'));
      } finally {
        if (!pending.isCompleted) pending.complete();
      }
      await selecting;
      expect(c.switchingProfileId, isNull);
      expect(api.writes.single.apply, isTrue);
      await c.shutdown();
    },
  );

  testWidgets('updating a subscription blocks profile switching', (
    tester,
  ) async {
    final server = _webProfile('server', 'NAS', 'sub');
    final other = _webProfile('other', 'Other', 'other');
    final pending = Completer<String>();
    var fetched = 0;
    final api = _Api()
      ..catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'server',
        profiles: [server, other],
      );
    final c = _webController(
      api,
      fetchSubscription: (_) {
        fetched++;
        return pending.future;
      },
    );
    await c.initialize();
    final updating = c.updateProfile('server');
    expect(c.updatingProfiles, contains('server'));
    expect(fetched, 1);

    await c.selectProfile('other');
    expect(c.activeProfileId, 'server');
    expect(c.switchingProfileId, isNull);
    expect(api.writes, isEmpty);

    pending.complete('rules: ["MATCH,REJECT"]');
    expect(await updating, isTrue);
    expect(c.updatingProfiles, isEmpty);
    expect(api.writes, hasLength(1));
    await c.shutdown();
  });

  testWidgets('switching a profile blocks subscription updates', (
    tester,
  ) async {
    final server = _webProfile('server', 'NAS', 'sub');
    final other = _webProfile('other', 'Other', 'other');
    final pending = Completer<void>();
    var fetched = 0;
    final api = _Api()
      ..catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'server',
        profiles: [server, other],
      )
      ..put = (_) => pending.future;
    final c = _webController(
      api,
      fetchSubscription: (_) async {
        fetched++;
        return 'rules: ["MATCH,REJECT"]';
      },
    );
    await c.initialize();

    final switching = c.selectProfile('other');
    for (var i = 0; i < 20 && c.switchingProfileId == null; i++) {
      await tester.pump();
    }
    expect(c.switchingProfileId, 'other');
    expect(await c.updateProfile('server'), isFalse);
    await c.updateAllProfiles();
    await expectLater(
      c.saveSubscription(server),
      throwsA(isA<CoreException>()),
    );
    c.openEditor('server');
    final editor = c.editorSession!;
    await c.saveEditor(editor);
    expect(c.editorSession, isNotNull);
    expect(fetched, 0);
    expect(c.updatingProfiles, isEmpty);
    c.closeEditor(discard: true);

    pending.complete();
    await switching;
    expect(c.activeProfileId, 'other');
    expect(c.switchingProfileId, isNull);
    expect(api.writes, hasLength(1));
    await c.shutdown();
  });

  testWidgets('Web active profile check blocks updates and still reapplies', (
    tester,
  ) async {
    final server = _webProfile('server', 'NAS', 'sub');
    final other = _webProfile('other', 'Other', 'other');
    var fetched = 0;
    final api = _Api()
      ..catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'server',
        profiles: [server, other],
      )
      ..liveRuntime = 'rules: ["MATCH,REJECT"]';
    final c = _webController(
      api,
      fetchSubscription: (_) async {
        fetched++;
        return 'rules: ["MATCH,DIRECT"]';
      },
    );
    await c.initialize();
    final pendingDiff = Completer<bool>();
    api.pendingDiff = pendingDiff;
    final selecting = c.selectProfile('server');
    for (var i = 0; i < 20 && api.diffs == 0; i++) {
      await tester.pump();
    }
    expect(api.diffs, 1);
    expect(await c.updateProfile('server'), isFalse);
    await c.updateAllProfiles();
    expect(fetched, 0);
    expect(c.updatingProfiles, isEmpty);

    pendingDiff.complete(false);
    await selecting;
    expect(c.activeProfileId, 'server');
    expect(api.writes, hasLength(1));
    expect(api.writes.single.apply, isTrue);
    await c.shutdown();
  });

  testWidgets('Connections refreshes named outbounds on entry and while open', (
    tester,
  ) async {
    final api = _Api();
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    api.proxies['Office'] = {'type': 'Direct'};
    api.connections['connections'] = [
      {
        'id': '1',
        'chains': ['Office'],
      },
    ];
    c.setTab('connections');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(c.connections.visible.single.route, ConnectionRoute.direct);
    api.proxies['Other'] = {'type': 'Reject'};
    api.connections['connections'] = [
      {
        'id': '2',
        'chains': ['Other'],
      },
    ];
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    expect(c.connections.visible, isEmpty);
    await c.shutdown();
  });

  testWidgets(
    'Web uses the server catalog and rejects stale saves without writing browser profiles',
    (tester) async {
      final storage = MemoryStore();
      final profile = Profile(
        id: 'server',
        name: 'NAS',
        url: 'https://example.invalid/sub',
        rawYaml: 'rules: []',
        updatedAt: DateTime(2026),
      );
      final api = _Api()
        ..catalog = ProfileCatalog(
          revision: '1',
          activeProfileId: 'server',
          profiles: [profile],
        );
      final c = _webController(api, storage: storage);
      await c.initialize();
      expect(c.activeProfile.name, 'NAS');
      expect(api.writes, isEmpty);
      await c.saveProfile(profileId: 'server', name: 'Renamed');
      expect(api.writes.single.apply, isFalse);
      expect(api.catalog.profiles.single.name, 'Renamed');
      await c.addLocalProfile(name: 'Local', content: 'rules: []');
      final added = c.activeProfileId;
      expect(api.catalog.activeProfileId, added);
      expect(api.catalog.profiles, hasLength(2));
      await c.selectProfile('server');
      await c.deleteProfile(added);
      expect(api.catalog.profiles.single.url, profile.url);
      expect(api.writes.last.apply, isFalse);
      expect(storage.profileSnapshot, isNull);
      api.catalog = ProfileCatalog(
        revision: '9',
        activeProfileId: 'server',
        profiles: [profile],
      );
      await expectLater(
        c.saveProfile(profileId: 'server', name: 'Stale'),
        throwsA(isA<ApiException>()),
      );
      await tester.pump();
      expect(c.activeProfile.name, 'NAS');
      expect(api.catalog.profiles.single.name, 'NAS');
      c.openEditor('server');
      final draft = c.editorSession!..textChanged('rules: [draft]');
      api.catalog = const ProfileCatalog(
        revision: '10',
        activeProfileId: '',
        profiles: [],
      );
      await tester.pump(const Duration(seconds: 4));
      expect(c.profiles, isEmpty);
      expect(c.activeProfileOrNull, isNull);
      expect(c.editorSession, same(draft));
      expect(c.editingProfile?.id, 'server');
      await expectLater(
        c.saveProfile(profileId: 'server', rawYaml: 'rules: []'),
        throwsA(isA<CoreException>()),
      );
      await c.shutdown();
    },
  );

  testWidgets(
    'Web publishes the new profile before reading its effective settings',
    (tester) async {
      final api = _Api();
      api.configs = () async => {'unified-delay': api.catalog.revision == '1'};
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      expect(c.unifiedDelay, isFalse);
      await c.addLocalProfile(name: 'first', content: 'rules: []');
      await tester.pump();
      expect(api.writes, hasLength(1));
      expect(c.unifiedDelay, isTrue);
      expect(c.webReadOnly, isFalse);
      await c.shutdown();
    },
  );

  testWidgets(
    'a failed first Web snapshot retries even on an unchanged catalog',
    (tester) async {
      final api = _Api()..configs = () async => throw ApiException.timeout();
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      expect(c.webReadOnly, isTrue);
      expect(api.exitRoutes, isEmpty);
      await c.setMode('direct');
      expect(api.catalog.revision, '0');
      api.configs = () async => {'mode': 'global'};
      await tester.pump(const Duration(seconds: 4));
      expect(c.webReadOnly, isFalse);
      expect(c.routingMode, 'global');
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true]);
      await c.shutdown();
    },
  );

  testWidgets(
    'Web ignores mixed revisions and resynchronizes on the next poll',
    (tester) async {
      final api = _Api();
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      api.catalog = const ProfileCatalog(
        revision: '1',
        activeProfileId: '',
        profiles: [],
      );
      api.observedRevision = '2';
      api.configs = () async => {'mode': 'direct'};
      await tester.pump(const Duration(seconds: 4));
      expect(c.routingMode, 'rule');
      expect(c.webReadOnly, isTrue);
      api.catalog = const ProfileCatalog(
        revision: '2',
        activeProfileId: '',
        profiles: [],
      );
      await tester.pump(const Duration(seconds: 4));
      expect(c.webReadOnly, isFalse);
      expect(c.routingMode, 'direct');
      await c.shutdown();
    },
  );

  testWidgets('Web rejection writes once, never synthesizes a rollback', (
    tester,
  ) async {
    final api = _Api();
    final payloads = <String>[];
    api.put = (yaml) async {
      payloads.add(yaml);
      throw ApiException('bad config', statusCode: 400);
    };
    final c = _webController(api);
    api.proxies['Office'] = {'type': 'Direct'};
    await c.connectWeb();
    await tester.pump();
    await expectLater(
      c.addLocalProfile(name: 'bad', content: 'rules: ["MATCH,MissingProxy"]'),
      throwsA(isA<ApiException>()),
    );
    expect(payloads.single, contains('MissingProxy'));
    expect(c.profiles, isEmpty);
    expect(c.running, isTrue);
    api.connections['connections'] = [
      {
        'id': 'after-rejection',
        'chains': ['Office'],
      },
    ];
    await c.fetchConnections();
    expect(c.connections.visible.single.route, ConnectionRoute.direct);
    await c.shutdown();
  });

  testWidgets(
    'an expired Web session closes the editor immediately and can reconnect',
    (tester) async {
      final api = _Api();
      final c = AppController(
        target: CoreTarget.web,
        launcher: _Launcher([WebCoreSession(api), WebCoreSession(_Api())]),
        storage: MemoryStore(),
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      await c.connectWeb();
      await c.addLocalProfile(name: 'test', content: 'rules: []');
      c.openEditor(c.activeProfileId);
      expect(c.editorSession, isNotNull);
      c.setProxySearch('fixture node');
      c.connections.setSearch('fixture host');
      c.logs.setSearch('private query');
      c.showToast('private message');
      final unauthorized = api.onUnauthorized!;
      unauthorized(ApiException('login', statusCode: 401));
      expect(c.supportsProfiles, isFalse);
      expect(c.profiles, isEmpty);
      expect(c.editorSession, isNull);
      expect(c.proxySearch, isEmpty);
      expect(c.connections.search, isEmpty);
      expect(c.logs.search, isEmpty);
      expect(c.toastNotifier.value, isNull);
      expect(c.coreVersion, isEmpty);
      await tester.pump();
      expect(c.running, isFalse);
      expect(c.webNeedsLogin, isTrue);
      await c.reconnect();
      unauthorized(ApiException('late response', statusCode: 401));
      await tester.pump();
      expect(c.supportsProfiles, isTrue);
      expect(c.webNeedsLogin, isFalse);
      await c.shutdown();
    },
  );

  testWidgets('empty core LAN list keeps the platform LAN address', (
    tester,
  ) async {
    PlatformAdapter.lanIPv4sOverride = () async => ['192.168.3.12'];
    addTearDown(() => PlatformAdapter.lanIPv4sOverride = null);
    final api = _Api()..info = {'lanIps': <String>[], 'mixedPort': 7890};
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([_Session(api: api)]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    expect(c.lanIp, '192.168.3.12');
    await c.shutdown();
  });

  testWidgets('Web reconnect keeps the current tab without a modal', (
    tester,
  ) async {
    final old = _Api();
    final unavailable = _Api()
      ..version = () async => throw ApiException('not ready', statusCode: 404);
    final timeout = _Api()..version = () async => throw ApiException.timeout();
    final next = _Api();
    final c = AppController(
      target: CoreTarget.web,
      launcher: _Launcher([
        WebCoreSession(old),
        WebCoreSession(unavailable),
        WebCoreSession(timeout),
        WebCoreSession(next),
      ]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.connectWeb();
    c.setTab('logs');
    for (var i = 0; i < 95; i++) {
      c.logs.addSystem('entry $i');
    }
    c.logs.setFilter('INFO');
    c.logs.setSearch('entry');
    await _mountWeb(tester, c);
    final list = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    ScrollableState scroll() => tester.state<ScrollableState>(list);
    final original = scroll();
    original.position.jumpTo(430);
    await tester.pumpAndSettle();
    void checkWorkspace() {
      expect(find.byType(LogsView), findsOneWidget);
      expect(find.text('重新检测'), findsNothing);
      expect(find.text('无法连接到 Clash-X 服务'), findsNothing);
      expect(find.text('正在连接 Clash-X 服务...'), findsNothing);
      expect(scroll(), same(original));
      expect(scroll().position.pixels, closeTo(430, 0.1));
      expect(c.logs.filter, 'INFO');
      expect(c.logs.search, 'entry');
      expect(c.activeTab, 'logs');
    }

    old.version = () async => throw ApiException('backend offline');
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(c.running, isFalse);
    expect(c.webReadOnly, isTrue);
    expect(c.webReconnecting, isTrue);
    checkWorkspace();
    for (final delay in [800, 1600]) {
      await tester.pump(Duration(milliseconds: delay));
      await tester.pump();
      expect(c.webReconnecting, isTrue);
      checkWorkspace();
    }
    await tester.pump(const Duration(milliseconds: 3200));
    await tester.pump();
    expect(c.running, isTrue);
    expect(c.webReadOnly, isFalse);
    checkWorkspace();
    await c.shutdown();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a Web import form survives recovery but not an expired login', (
    tester,
  ) async {
    final old = _Api();
    final next = _Api();
    final c = AppController(
      target: CoreTarget.web,
      launcher: _Launcher([WebCoreSession(old), WebCoreSession(next)]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.connectWeb();
    c.setTab('profiles');
    await _mountWeb(tester, c);
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    final form = find.byType(ProfileDialog);
    final fields = find.descendant(of: form, matching: find.byType(TextField));
    const url = 'https://example.invalid/unsubmitted';
    await tester.enterText(fields.first, 'Draft');
    await tester.enterText(fields.last, url);
    final input = tester.widget<TextField>(fields.last).controller!;
    final submit = find.widgetWithText(PrimaryButton, '导入');
    void checkForm({required bool enabled}) {
      expect(tester.widget<PrimaryButton>(submit).enabled, enabled);
      expect(tester.widget<TextField>(fields.first).controller!.text, 'Draft');
      expect(tester.widget<TextField>(fields.last).controller, same(input));
      expect(input.text, url);
      expect(old.writes, isEmpty);
      expect(next.writes, isEmpty);
    }

    old.version = () async => throw ApiException.timeout();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    checkForm(enabled: false);
    await tester.tap(submit);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    checkForm(enabled: true);
    next.onUnauthorized!(ApiException('login', statusCode: 401));
    await tester.pumpAndSettle();
    expect(form, findsNothing);
    expect(find.text(url), findsNothing);
    expect(find.text('需要登录'), findsOneWidget);
    expect(c.logs.visible, isEmpty);
    await c.shutdown();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Web reconnect preserves an open editor draft', (tester) async {
    final old = _Api();
    final next = _Api();
    final c = AppController(
      target: CoreTarget.web,
      launcher: _Launcher([WebCoreSession(old), WebCoreSession(next)]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    old.catalog = next.catalog = ProfileCatalog(
      revision: '1',
      activeProfileId: 'test',
      profiles: [
        Profile(
          id: 'test',
          name: '示例配置',
          rawYaml: 'rules: []',
          updatedAt: DateTime(2025),
        ),
      ],
    );
    await c.connectWeb();
    c.openEditor('test');
    await _mountWeb(tester, c);
    await tester.pumpAndSettle();
    const draft = 'rules: ["MATCH,DIRECT"]\n# draft';
    final field = find.byType(CodeEditor);
    final editor = tester.widget<CodeEditor>(field).controller!;
    editor.text = draft;
    const selection = CodeLineSelection(
      baseIndex: 0,
      baseOffset: 2,
      extentIndex: 0,
      extentOffset: 7,
    );
    editor.selection = selection;
    await tester.pump();
    final save = find.widgetWithText(PrimaryButton, '保存');
    expect(c.editorHasChanges, isTrue);
    old.version = () async => throw ApiException('backend offline');
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(c.running, isFalse);
    expect(c.webReconnecting, isTrue);
    expect(c.activeTab, 'profiles');
    expect(tester.widget<CodeEditor>(field).controller, same(editor));
    expect(editor.selection, selection);
    expect(tester.widget<PrimaryButton>(save).enabled, isFalse);
    await tester.tap(save);
    expect(old.writes, isEmpty);
    expect(c.editorSession!.text, draft);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(c.running, isTrue);
    expect(c.editorSession!.text, draft);
    expect(tester.widget<CodeEditor>(field).controller, same(editor));
    expect(editor.selection, selection);
    expect(tester.widget<PrimaryButton>(save).enabled, isTrue);
    expect(next.writes, isEmpty);
    expect(c.activeTab, 'profiles');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(next.writes.single.profile!.rawYaml, draft);
    expect(c.editorSession, isNull);
    await c.shutdown();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mobile in [false, true]) {
    testWidgets(
      'latency cards reveal each result before batch completion (mobile=$mobile)',
      (tester) async {
        final api = _DelayApi();
        api.proxies.addAll({
          'slow': {'type': 'Vless'},
          'REJECT': {'type': 'Reject'},
          'G': {
            'type': 'Selector',
            'all': ['slow', 'fast', 'REJECT'],
            'now': 'slow',
          },
        });
        api.providerProxies = {
          'P': {
            'vehicleType': 'HTTP',
            'proxies': [
              {'name': 'fast', 'type': 'Trojan'},
            ],
          },
        };
        final c = _webController(api)..activeTab = 'proxies';
        await c.connectWeb();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildCxTheme(dark: false),
            home: AppScope(
              controller: c,
              child: Material(child: ProxiesView(isMobile: mobile)),
            ),
          ),
        );
        Finder spinner(String name) => find.descendant(
          of: find.byKey(ValueKey(name)),
          matching: find.byType(CircularProgressIndicator),
        );
        await tester.tap(find.byTooltip('一键测速'));
        await tester.pump();
        expect(spinner('fast'), findsOneWidget);
        api.fast.complete(26);
        await tester.pump();
        expect(find.text('26 ms'), findsOneWidget);
        expect(spinner('fast'), findsNothing);
        expect(spinner('slow'), findsOneWidget);
        expect(spinner('REJECT'), findsNothing);
        expect(find.byTooltip('测速中...'), findsOneWidget);
        api.slow.complete(null);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(find.text('超时'), findsOneWidget);
        expect(find.text('26 ms'), findsOneWidget);
        expect(find.byTooltip('一键测速'), findsOneWidget);
        await c.shutdown();
      },
    );
  }

  for (final path in ['desktop', 'web', 'remote']) {
    testWidgets('profile change retires old proxy choices ($path)', (
      tester,
    ) async {
      final api = _ProxyApi();
      final desktop = path == 'desktop';
      final c = AppController(
        target: desktop ? CoreTarget.desktop : CoreTarget.web,
        launcher: _Launcher([
          desktop ? _Session(api: api) : WebCoreSession(api),
        ]),
        storage: MemoryStore(),
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      await c.reconnect();
      await tester.pump();
      expect(c.currentGroup?.nodes.last.name, 'Old');
      var publishedStaleGroups = false;
      c.addListener(() {
        if (c.activeProfileOrNull?.name == 'New' &&
            c.currentGroup?.nodes.last.name == 'Old') {
          publishedStaleGroups = true;
        }
      });
      final pending = api.pendingProxies = Completer<Map<String, dynamic>>();
      Future<void>? commit;
      if (path == 'remote') {
        api.catalog = ProfileCatalog(
          revision: '1',
          activeProfileId: 'new',
          profiles: [
            Profile(
              id: 'new',
              name: 'New',
              rawYaml: 'rules: []',
              updatedAt: DateTime(2026),
            ),
          ],
        );
        await tester.pump(const Duration(seconds: 4));
      } else {
        commit = c.addLocalProfile(name: 'New', content: 'rules: []');
      }
      await tester.pump();
      expect(c.activeProfile.name, 'New');
      expect(publishedStaleGroups, isFalse);
      await c.selectNode('Old');
      expect(api.selections, isEmpty);
      expect(c.proxyGroups, isEmpty);
      expect(c.leafNodeCount, 0);
      pending.completeError(ApiException.timeout());
      await tester.pump();
      await commit;
      await c.selectNode('Old');
      expect(api.selections, isEmpty);

      api.pendingProxies = null;
      api.proxies['Group']['all'] = ['First', 'New'];
      await c.fetchProxies();
      await c.selectNode('Old');
      await c.selectNode('New');
      expect(api.selections, ['New']);
      expect(api.selectionRevisions, [desktop ? null : '1']);
      await c.shutdown();
    });
  }

  testWidgets('node, mode and profile writes share submission order', (
    tester,
  ) async {
    final api = _ProxyApi()..pendingSelection = Completer();
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();

    final node = c.selectNode('Old');
    final mode = c.setMode('global');
    final profile = c.addLocalProfile(name: 'New', content: 'rules: []');
    await tester.pump();
    expect(api.selections, ['Old']);
    expect(api.catalog.revision, '0');
    expect(api.writes, isEmpty);
    expect(c.currentGroup?.now, 'First');
    expect(c.proxyList.pendingNode('Group'), 'Old');

    api.pendingSelection!.complete();
    await Future.wait([node, mode, profile]);
    expect(api.writes.single.revision, '1');
    expect(api.catalog.revision, '2');
    expect(c.activeProfile.name, 'New');
    await c.shutdown();
  });

  testWidgets('power is busy as soon as it queues behind a node change', (
    tester,
  ) async {
    final api = _ProxyApi()..pendingSelection = Completer();
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([_Session(api: api)]),
      storage: MemoryStore(),
      streams: _Streams(),
      writeProxy:
          ({
            required enable,
            required host,
            required port,
            fast = false,
          }) async {},
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    final selection = c.selectNode('Old');
    await tester.pump();
    final power = c.togglePower();
    expect(c.masterBusy, isTrue);
    expect(c.canTogglePower, isFalse);
    expect(c.canSetTun, isFalse);
    expect(c.canSetSystemProxy, isFalse);
    expect(c.proxyMasterOn, isFalse);
    api.pendingSelection!.complete();
    await Future.wait([selection, power]);
    expect(c.masterBusy, isFalse);
    expect(c.proxyMasterOn, isTrue);
    await c.shutdown();
  });

  testWidgets('stop retires a profile edit queued behind a node selection', (
    tester,
  ) async {
    final api = _ProxyApi()..pendingSelection = Completer();
    final storage = MemoryStore();
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([_Session(api: api), _Session()]),
      storage: storage,
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    final selection = c.selectNode('Old');
    await tester.pump();
    expect(api.selections, ['Old']);
    final edit = expectLater(
      c.addLocalProfile(name: 'Retired', content: 'rules: []'),
      throwsA(isA<CoreException>()),
    );
    final stopped = c.stopLocal();
    api.pendingSelection!.complete();
    await Future.wait([selection, edit, stopped]);
    expect(c.running, isFalse);
    expect(storage.profileSnapshot, isNull);
    expect(c.profiles, isEmpty);
    await c.startLocal();
    await c.addLocalProfile(name: 'Current', content: 'rules: []');
    expect(c.profiles.single.name, 'Current');
    await c.shutdown();
  });

  testWidgets('waking during a selection preserves its confirmation', (
    tester,
  ) async {
    final api = _ProxyApi()..pendingSelection = Completer();
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    final selection = c.selectNode('Old');
    await tester.pump();
    expect(api.selections, ['Old']);
    c.setForeground(false);
    c.setForeground(true);
    await tester.pump();
    expect(c.proxyList.pendingNode('Group'), 'Old');
    // The service committed just after the foreground refresh, then the
    // response was lost. The refresh must not win over the confirmation.
    api.proxies['Group']['now'] = 'Old';
    api.pendingSelection!.completeError(ApiException.timeout());
    await selection;
    expect(c.proxyList.ready, isTrue);
    expect(c.proxyList.pendingNode('Group'), isNull);
    expect(c.currentGroup?.now, 'Old');
    expect(api.selections, ['Old']);
    await c.shutdown();
  });

  testWidgets('Web selections keep the revision captured at click time', (
    tester,
  ) async {
    final api = _ProxyApi()..pendingSelection = Completer();
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    final first = c.selectNode('Old');
    final queued = c.selectNode('First');
    await tester.pump();
    expect(api.selectionRevisions, ['0']);
    // Another browser can still change the revision while our queue waits.
    await api.patchRuntime({'mode': 'global'}, revision: '0');
    expect(api.catalog.revision, '1');
    api.pendingSelection!.complete();
    await Future.wait([first, queued]);
    expect(api.selectionRevisions, ['0', '0']);
    expect(c.toastNotifier.value?.message, '配置已更新');
    expect(c.webReadOnly, isFalse);
    await c.selectNode('Old');
    expect(api.selectionRevisions, ['0', '0', '1']);
    await c.shutdown();
  });

  testWidgets('Web selection conflict discards its queue and stale poll', (
    tester,
  ) async {
    final api = _ProxyApi();
    api.proxies['Group']['all'] = ['First', 'Old', 'Other'];
    final c = _webController(api);
    await c.connectWeb();
    await tester.pump();
    final pending = api.pendingPoll = Completer<ProfileCatalog?>();
    await tester.pump(const Duration(seconds: 4));
    api.pendingPoll = null;
    api.catalog = ProfileCatalog(
      revision: '2',
      activeProfileId: 'other',
      profiles: [
        Profile(
          id: 'other',
          name: 'Other',
          rawYaml: 'rules: []',
          updatedAt: DateTime(2026),
        ),
      ],
    );
    await Future.wait([c.selectNode('Old'), c.selectNode('Other')]);
    expect(c.activeProfileId, 'other');
    expect(c.currentGroup?.now, 'First');
    expect(c.webReadOnly, isFalse);
    pending.complete(null);
    await tester.pump();
    expect(api.selections, ['Old']);
    expect(api.selectionRevisions, ['0']);
    await c.selectNode('Other');
    expect(api.selectionRevisions, ['0', '2']);
    await c.shutdown();
  });

  testWidgets('reconnected Web groups are read-only until confirmed', (
    tester,
  ) async {
    final old = _ProxyApi();
    final next = _ProxyApi()..pendingProxies = Completer();
    old.catalog = next.catalog = ProfileCatalog(
      revision: '1',
      activeProfileId: 'profile',
      profiles: [
        Profile(
          id: 'profile',
          name: 'Same',
          rawYaml: 'rules: []',
          updatedAt: DateTime(2026),
        ),
      ],
    );
    final c = AppController(
      target: CoreTarget.web,
      launcher: _Launcher([WebCoreSession(old), WebCoreSession(next)]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.connectWeb();
    await tester.pump();
    old.version = () async => throw ApiException.timeout();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
    expect(c.webReconnecting, isTrue);
    expect(c.currentGroup?.nodes.last.name, 'Old');
    await tester.pump(const Duration(seconds: 1));
    expect(c.running, isTrue);
    expect(c.currentGroup?.nodes.last.name, 'Old');
    await c.selectNode('Old');
    expect(next.selections, isEmpty);
    next.pendingProxies!.complete(next.proxies);
    await tester.pump();
    await c.selectNode('Old');
    expect(next.selections, ['Old']);
    await c.shutdown();
  });

  testWidgets('provider profile count waits for live proxies to load', (
    tester,
  ) async {
    final api = _Api();
    api.proxies.addAll({
      'Proxy': {
        'name': 'Proxy',
        'type': 'Selector',
        'all': [for (var i = 0; i < 8; i++) 'node$i'],
        'now': 'node0',
      },
    });
    api.providerProxies = {
      'provider': {
        'name': 'provider',
        'vehicleType': 'HTTP',
        'proxies': [
          for (var i = 0; i < 8; i++) {'name': 'node$i', 'type': 'Shadowsocks'},
        ],
      },
    };
    final profile = Profile(
      id: 'test',
      name: '订阅',
      rawYaml:
          'proxies:\n  - {name: inline, type: direct}\nproxy-providers:\n  provider: {type: http}',
      updatedAt: DateTime(2025),
    );
    final c = _webController(api);
    api.catalog = ProfileCatalog(
      revision: '1',
      activeProfileId: 'test',
      profiles: [profile],
    );
    expect(c.profileNodeSummary(profile), (nodes: null, loading: false));
    await c.connectWeb();
    expect(c.profileNodeSummary(profile), (nodes: null, loading: true));
    await tester.pump();
    await tester.pump();
    expect(c.profileNodeSummary(profile), (nodes: 8, loading: false));
    api.version = () async => throw ApiException.timeout();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
    expect(c.webReconnecting, isTrue);
    expect(c.profileNodeSummary(profile), (nodes: 8, loading: false));
    expect(c.currentGroup!.nodes, hasLength(8));
    await c.shutdown();
  });

  testWidgets(
    'traffic samples update panels without notifying the entire app',
    (tester) async {
      final streams = _Streams();
      final c = _webController(_Api(), streams: streams);
      await c.connectWeb();
      await tester.pump();
      var panels = 0;
      var app = 0;
      c.traffic.addListener(() => panels++);
      c.addListener(() => app++);
      streams.traffic({'up': 0, 'down': 0});
      expect(panels, 0);
      streams.traffic({'up': 2, 'down': 5, 'upTotal': 20, 'downTotal': 60});
      streams.traffic({'up': 3, 'down': 7});
      expect(panels, 2);
      expect(app, 0);
      expect(c.downHistory.reversed.take(2), [7, 5]);
      expect(c.upSpeed, 3);
      expect(c.downTotal, 60);
      await c.shutdown();
    },
  );

  testWidgets('core network event refreshes LAN and exit IP without polling', (
    tester,
  ) async {
    final streams = _Streams();
    final api = _Api()
      ..info = {
        'lanIps': ['192.168.1.20'],
      };
    final c = _webController(api, streams: streams);
    await c.connectWeb();
    await tester.pump();
    expect(c.lanIp, '192.168.1.20');
    expect(streams.networkUri?.path, '/cx/network');
    streams.network!({'revision': 7});
    await tester.pump();
    final baselineChecks = api.exitChecks;

    api.info = {
      'lanIps': ['10.0.0.8'],
    };
    streams.network!({'revision': 8, 'reason': 'system'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(c.lanIp, '10.0.0.8');
    expect(api.exitChecks, greaterThan(baselineChecks));
    expect(c.logs.visible.last.message, '检测到网络变化，已刷新内核网络与 DNS 缓存');
    expect(c.running, isTrue);

    final checks = api.exitChecks;
    final polls = api.polls;
    streams.network!({'revision': 8, 'reason': 'system'});
    await tester.pump(const Duration(milliseconds: 350));
    expect(api.exitChecks, checks);
    expect(api.polls, polls);

    api.info = {
      'lanIps': ['172.16.0.9'],
    };
    streams.network!({'revision': 1});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(c.lanIp, '172.16.0.9');
    await c.shutdown();
  });

  testWidgets(
    'a network change during a Web mode write still refreshes direct exit',
    (tester) async {
      final streams = _Streams();
      final patch = Completer<void>();
      final api = _Api()..patch = (_) => patch.future;
      final c = _webController(api, streams: streams);
      await c.connectWeb();
      await tester.pump();
      final changing = c.setMode('global');
      await tester.pump();
      streams.network!({'revision': 2, 'reason': 'system'});
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true]);
      api.configs = () async => {'mode': 'global'};
      patch.complete();
      await changing;
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true, true]);
      await c.shutdown();
    },
  );

  testWidgets('network baseline survives hiding but resets on a new session', (
    tester,
  ) async {
    final streams = _Streams();
    final first = _Api();
    final next = _Api();
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([_Session(api: first), _Session(api: next)]),
      storage: MemoryStore(),
      streams: streams,
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    final stale = streams.network!;
    stale({'revision': 1});
    c.setForeground(false);
    c.setForeground(true);
    await tester.pump();
    final polls = first.polls;
    stale({'revision': 2, 'reason': 'system'});
    expect(first.polls, polls);
    streams.network!({'revision': 2});
    await tester.pump();
    expect(first.polls, polls + 1);
    c.setForeground(false);
    await c.stopLocal();
    await c.startLocal();
    c.setForeground(true);
    await tester.pump();
    final baseline = next.polls;
    streams.network!({'revision': 0});
    await tester.pump();
    expect(next.polls, baseline);
    await c.shutdown();
  });

  testWidgets('a network change supersedes the initial exit IP check', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    final api = _ProxyApi()..pendingProxies = pending;
    final streams = _Streams();
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([_Session(api: api)]),
      storage: MemoryStore(),
      streams: streams,
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    streams.network!({'revision': 1});
    streams.network!({'revision': 2, 'reason': 'system'});
    await tester.pump(const Duration(milliseconds: 350));
    expect(api.exitChecks, 1);
    pending.complete(api.proxies);
    await tester.pump();
    expect(api.exitChecks, 1);
    await c.shutdown();
  });

  testWidgets('a native refresh from before hide cannot start a second probe', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    final api = _ProxyApi()..pendingProxies = pending;
    final c = AppController(
      target: CoreTarget.desktop,
      launcher: _Launcher([_Session(api: api)]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.startLocal();
    await tester.pump();
    expect(api.exitChecks, 0);
    c.setForeground(false);
    api.pendingProxies = null;
    c.setForeground(true);
    await tester.pump();
    expect(api.exitChecks, 1);
    pending.complete(api.proxies);
    await tester.pump();
    expect(api.exitChecks, 1);
    await c.shutdown();
  });

  testWidgets('Web reconnects automatically after a failed health check', (
    tester,
  ) async {
    final unavailable = _Api()
      ..version = () async => throw ApiException('backend offline');
    final available = _Api();
    final c = AppController(
      target: CoreTarget.web,
      launcher: _Launcher([
        WebCoreSession(unavailable),
        WebCoreSession(available),
      ]),
      storage: MemoryStore(),
      streams: _Streams(),
    );
    addTearDown(c.dispose);
    await c.connectWeb();
    expect(c.running, isFalse);
    expect(c.connecting, isTrue);
    expect(c.webNeedsLogin, isFalse);
    expect(c.coreError, 'backend offline');

    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    await tester.pump();
    expect(c.running, isTrue);
    expect(c.connecting, isFalse);
    expect(c.coreError, isNull);
    await c.shutdown();
  });

  testWidgets(
    '401 on retry clears the retained data and stops all automatic attempts',
    (tester) async {
      final first = _Api();
      final expired = _Api()
        ..version = () async => throw ApiException('login', statusCode: 401);
      final launcher = _Launcher([
        WebCoreSession(first),
        WebCoreSession(expired),
      ]);
      final streams = _Streams();
      final c = AppController(
        target: CoreTarget.web,
        launcher: launcher,
        streams: streams,
        storage: MemoryStore(),
      );
      addTearDown(c.dispose);
      await c.connectWeb();
      await c.addLocalProfile(name: 'test', content: 'rules: []');
      c.openEditor(c.activeProfileId);
      c.editorSession!.textChanged('rules: [draft]');
      streams.traffic({'up': 1, 'down': 2, 'upTotal': 10, 'downTotal': 20});
      first.connections['connections'] = [
        {
          'id': 'one',
          'chains': ['DIRECT'],
        },
      ];
      first.version = () async => throw ApiException.timeout();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(c.webReconnecting, isTrue);
      expect(c.editorHasChanges, isTrue);
      expect(c.downTotal, 20);
      expect(c.connections.count.value, 1);
      expect(c.profiles, isNotEmpty);
      await tester.pump(const Duration(milliseconds: 800));
      expect(c.webReconnecting, isFalse);
      expect(c.webNeedsLogin, isTrue);
      expect(c.supportsProfiles, isFalse);
      expect(c.editorSession, isNull);
      expect(c.profiles, isEmpty);
      expect(c.downTotal, 0);
      expect(c.connections.visible, isEmpty);
      expect(c.logs.visible, isEmpty);
      c.setForeground(false);
      c.setForeground(true);
      await tester.pump(const Duration(minutes: 2));
      expect(launcher.attempts, 2);
      await c.shutdown();
    },
  );

  testWidgets('Web startup timeout uses an actionable message', (tester) async {
    final never = Completer<String>();
    final api = _Api()..version = () => never.future;
    final c = _webController(api);
    final connecting = c.connectWeb();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 10));
    await connecting;
    expect(c.connecting, isTrue);
    expect(c.running, isFalse);
    expect(c.webNeedsLogin, isFalse);
    expect(c.coreError, '连接 Clash-X 服务超时，请确认服务仍在运行且未被本机代理拦截');
    expect(c.coreError, isNot(contains('TimeoutException')));
    await c.shutdown();
  });

  for (final stable in [false, true]) {
    testWidgets(
      'three core exits pause recovery even with healthy probes: $stable',
      (tester) async {
        final sessions = List.generate(
          5,
          (i) => _Session(mixedPort: 40001 + i, configuredMixedPort: 40001 + i),
        );
        final h = _Harness(CoreTarget.desktop, sessions);
        await h.core.start();
        await h.core.setSystemProxy(true);
        for (var i = 0; i < 3; i++) {
          if (stable) {
            for (var probe = 0; probe < 3; probe++) {
              await tester.pump(const Duration(seconds: 5));
            }
          }
          sessions[i].exit();
          await tester.pump();
          expect(h.core.systemProxyMayBeActive, isFalse);
          await tester.pump(Duration(milliseconds: stable ? 800 : 1600));
          expect(h.core.running, i < 2);
        }
        expect(h.launcher.attempts, 3);
        expect(h.errors.single, contains('暂停自动重启'));
        await tester.pump(const Duration(minutes: 1));
        expect(h.launcher.attempts, 3);
        if (stable) {
          await h.core.toggleMaster(); // Clear the previous takeover intent.
          await h.core.toggleMaster(); // Start from the desktop power switch.
        } else {
          await h.core.start();
        }
        expect(h.enabledPorts, [40001, 40002, 40003, 40004]);
        sessions[3].exit();
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        expect(h.core.api, same(sessions[4].api));
        await h.core.shutdown();
      },
    );
  }

  for (final veto in [false, true]) {
    testWidgets('quit defers a pending TUN retry until veto: $veto', (
      tester,
    ) async {
      final first = _Session();
      final next = _Session();
      final h = _Harness(CoreTarget.desktop, [first, next]);
      h.store.value = AppSettings(tunEnabled: true, proxyEnabled: true);
      await h.core.start();
      first.exit();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 790));
      final pending = Completer<void>();
      final quit = h.core.holdStartsDuringExit(() async {
        await pending.future;
        if (!veto) await h.core.shutdown();
        return !veto;
      });
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.launcher.attempts, 1);
      pending.complete();
      expect(await quit, !veto);
      await tester.pump();
      expect(h.launcher.attempts, veto ? 2 : 1);
      await h.core.shutdown();
    });
  }

  testWidgets('slow preferences release control but keep disk writes ordered', (
    tester,
  ) async {
    final h = _Harness(CoreTarget.desktop, []);
    final pending = h.storage.writing = Completer<void>();
    final first = h.core.setMode('global');
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await first;
    expect(h.errors.single, contains('超时'));
    h.storage.writing = null;
    final second = h.core.setMode('rule');
    await tester.pump();
    expect(h.store.value.mode, 'rule');
    expect(h.storage.settingsSnapshot, isNull);
    pending.complete();
    await second;
    expect(jsonDecode(h.storage.settingsSnapshot!)['mode'], 'rule');
  });

  testWidgets('stop invalidates a retry even behind a slow settings write', (
    tester,
  ) async {
    final first = _Session();
    final next = _Session();
    final h = _Harness(CoreTarget.desktop, [first, next]);
    await h.core.start();
    first.exit();
    await tester.pump();
    h.storage.writing = Completer();
    final change = h.core.setMode('global');
    await tester.pump();
    final stop = h.core.stop();
    await tester.pump(const Duration(milliseconds: 900));
    h.storage.writing!.complete();
    await Future.wait([change, stop]);
    await tester.pump(const Duration(minutes: 1));
    expect(next.starts, 0);
    expect(h.core.phase, CorePhase.idle);
    await h.core.start();
    expect(next.starts, 1);
    await h.core.shutdown();
  });

  testWidgets(
    'TUN transition rejected during proxy restore keeps previous running intent',
    (tester) async {
      final live = _Session();
      final h = _Harness(CoreTarget.desktop, [live]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      h.failRestore = true;
      await h.core.setTun(true);
      expect(h.errors.single, contains('proxy restore failed'));
      expect(h.store.value.tunEnabled, isFalse);
      expect(h.store.value.resumeTunEnabled, isFalse);
      expect(h.store.value.systemProxyEnabled, isTrue);
      expect(h.core.running, isTrue);
      expect(live.stops, 0);
      expect(h.launcher.attempts, 1);
      h.failRestore = false;
      await h.core.shutdown();
    },
  );

  testWidgets(
    'repeated failed restarts leave no OS proxy pointed at the dead listener',
    (tester) async {
      final first = _Session();
      final failures = List.generate(
        3,
        (_) => _Session()..starting = Completer<void>(),
      );
      final h = _Harness(CoreTarget.desktop, [first, ...failures]);
      await h.core.start();
      await h.core.setSystemProxy(true);
      first.exit();
      await tester.pump();
      expect(h.writes.map((w) => w.enabled), [true, false]);
      for (var i = 0; i < failures.length; i++) {
        await tester.pump(Duration(milliseconds: 800 << i));
        expect(failures[i].starts, 1);
        failures[i].starting!.completeError(CoreException('offline'));
        await tester.pump();
        expect(h.core.systemProxyMayBeActive, isFalse);
      }
      await tester.pump(const Duration(minutes: 2));
      expect(h.launcher.attempts, 4);
      expect(h.store.value.systemProxyEnabled, isTrue);
      expect(h.core.running, isFalse);
      await h.core.shutdown();
    },
  );

  testWidgets(
    'terminal startup failure leaves no repeated elevation or OS takeover',
    (tester) async {
      final failed = _Session()..starting = Completer();
      final h = _Harness(CoreTarget.desktop, [failed]);
      final start = h.core.start();
      await tester.pump();
      failed.starting!.completeError(CoreStartupRejected('invalid config'));
      await start;
      await tester.pump(const Duration(minutes: 1));
      expect(h.launcher.attempts, 1);
      expect(h.core.error, 'invalid config');
      expect(h.core.systemProxyMayBeActive, isFalse);
      await h.core.shutdown();
    },
  );

  testWidgets(
    'an explicit stop clears takeover intent even for a TUN-only session',
    (tester) async {
      final h = _Harness(CoreTarget.desktop, [_Session(), _Session()]);
      h.store.value = AppSettings(
        tunEnabled: true,
        proxyEnabled: true,
        resumeTunEnabled: true,
      );
      await h.core.start();
      await h.core.stop();
      expect(h.store.value.tunEnabled, isFalse);
      expect(h.store.value.proxyEnabled, isFalse);
      expect(h.store.value.resumeTunEnabled, isTrue);
      await h.core.start();
      expect(h.launcher.elevations, [true, false]);
      await h.core.shutdown();
    },
  );

  testWidgets('hidden Web tabs stop probes and streams, then resume once', (
    tester,
  ) async {
    final streams = _Streams();
    final api = _Api();
    var health = 0;
    api.version = () async {
      health++;
      return 'ok';
    };
    final c = _webController(api, streams: streams);
    await c.connectWeb();
    await tester.pump();
    final before = api.polls;
    final probes = api.exitChecks;
    final old = streams.traffic;
    c.setForeground(false);
    c.setForeground(false);
    await tester.pump(const Duration(seconds: 12));
    expect(api.polls, before);
    expect(api.exitChecks, probes);
    expect(streams.stops, 1);
    expect(health, 1);
    expect(c.running, isTrue);
    c.setForeground(true);
    c.setForeground(true);
    await tester.pump();
    expect(health, 2);
    expect(streams.starts, 2);
    expect(api.polls, before + 1);
    old({'up': 999, 'down': 999});
    expect(c.upSpeed, 0);
    streams.traffic({'up': 20, 'down': 5});
    expect(c.upSpeed, 20);
    await c.shutdown();
  });

  testWidgets('a hidden Web page delays even the initial handshake', (
    tester,
  ) async {
    final streams = _Streams();
    final api = _Api();
    var probes = 0;
    api.version = () async => 'v${++probes}';
    final c = _webController(api, streams: streams)..setForeground(false);
    await c.initialize();
    await tester.pump(const Duration(minutes: 10));
    expect(c.supportsProfiles, isFalse);
    expect(c.webReconnecting, isFalse);
    expect(probes, 0);
    expect(streams.starts, 0);
    c.setForeground(true);
    c.setForeground(true);
    await tester.pump();
    expect(probes, 1);
    expect(streams.starts, 1);
    expect(c.running, isTrue);
    await c.shutdown();
  });

  testWidgets('the first Web 404 is not an authorized workspace', (
    tester,
  ) async {
    final api = _Api()
      ..version = () async => throw ApiException('missing', statusCode: 404);
    final c = _webController(api);
    await c.connectWeb();
    await _mountWeb(tester, c);
    c.setForeground(false);
    c.setForeground(true);
    await tester.pump(const Duration(minutes: 2));
    expect(c.connecting, isFalse);
    expect(c.webReconnecting, isFalse);
    expect(find.text('等待核心启动...'), findsOneWidget);
    expect(find.text('日志'), findsNothing);
    await c.shutdown();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'wake discards failures and an outstanding probe from before hide',
    (tester) async {
      final api = _Api();
      final c = _webController(api);
      await c.connectWeb();
      final late = Completer<String>();
      var probes = 0;
      api.version = () async {
        switch (++probes) {
          case 1:
          case 3:
            throw ApiException.timeout();
          case 2:
            return late.future;
          default:
            return 'vAwake';
        }
      };
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      c.setForeground(false);
      c.setForeground(true);
      await tester.pump();
      expect(probes, 3);
      late.completeError(ApiException.timeout());
      await tester.pump();
      expect(c.running, isTrue);
      expect(api.closes, 0);
      await tester.pump(const Duration(seconds: 5));
      expect(probes, 4);
      expect(c.coreVersion, 'vAwake');
      await c.shutdown();
    },
  );

  testWidgets(
    'a hidden retry sleeps and an ongoing handshake is not duplicated',
    (tester) async {
      final first = _Api();
      final pending = Completer<String>();
      final next = _Api();
      var probes = 0;
      next.version = () {
        probes++;
        return pending.future;
      };
      final streams = _Streams();
      final launcher = _Launcher([WebCoreSession(first), WebCoreSession(next)]);
      final c = AppController(
        target: CoreTarget.web,
        launcher: launcher,
        storage: MemoryStore(),
        streams: streams,
      );
      addTearDown(c.dispose);
      await c.connectWeb();
      first.version = () async => throw ApiException.timeout();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(c.webReconnecting, isTrue);
      c.setForeground(false);
      await tester.pump(const Duration(hours: 1));
      expect(launcher.attempts, 1);
      c.setForeground(true);
      await tester.pump();
      expect(launcher.attempts, 2);
      expect(probes, 1);
      c.setForeground(false);
      c.setForeground(true);
      await tester.pump();
      expect(probes, 1);
      expect(c.webReconnecting, isTrue);
      c.setForeground(false);
      pending.complete('vNext');
      await tester.pump(const Duration(minutes: 5));
      expect(c.running, isTrue);
      expect(streams.starts, 1);
      expect(probes, 1);
      c.setForeground(true);
      await tester.pump();
      expect(launcher.attempts, 2);
      expect(streams.starts, 2);
      expect(probes, 2);
      await c.shutdown();
    },
  );

  testWidgets(
    'a command during a pending Web handshake cannot run on recovery',
    (tester) async {
      final version = Completer<String>();
      final api = _Api()..version = () => version.future;
      final c = _webController(api);
      final handshake = c.connectWeb();
      await tester.pump();
      final rejected = c.setMode('global');
      version.complete('vNext');
      await Future.wait([handshake, rejected]);
      expect(c.running, isTrue);
      expect(api.catalog.revision, '0');
      expect(c.routingMode, 'rule');
      await c.shutdown();
    },
  );

  testWidgets(
    'a Web write already sent can finish in the background without replay',
    (tester) async {
      final api = _Api();
      final patch = Completer<void>();
      var writes = 0;
      var probes = 0;
      api.version = () async => 'v${++probes}';
      api.patch = (_) {
        writes++;
        return patch.future;
      };
      final c = _webController(api);
      await c.connectWeb();
      final saving = c.setMode('global');
      await tester.pump();
      expect(writes, 1);
      c.setForeground(false);
      api.configs = () async => {'mode': 'global'};
      patch.complete();
      await saving;
      await tester.pump(const Duration(minutes: 2));
      expect(probes, 1);
      expect(c.routingMode, 'global');
      c.setForeground(true);
      await tester.pump();
      expect(probes, 2);
      expect(writes, 1);
      expect(api.catalog.revision, '1');
      await c.shutdown();
    },
  );

  testWidgets(
    'a new catalog read on wake supersedes an outstanding background result',
    (tester) async {
      final api = _Api();
      final c = _webController(api);
      await c.connectWeb();
      final old = Completer<ProfileCatalog?>();
      api.pendingPoll = old;
      await tester.pump(const Duration(seconds: 4));
      c.setForeground(false);
      api.pendingPoll = null;
      api.catalog = ProfileCatalog(
        revision: '2',
        activeProfileId: 'fresh',
        profiles: [
          Profile(
            id: 'fresh',
            name: 'Fresh',
            rawYaml: 'rules: []',
            updatedAt: DateTime(2026),
          ),
        ],
      );
      api.configs = () async => {
        'mode': 'global',
        'tun': {'enable': true},
      };
      c.setForeground(true);
      await tester.pump();
      expect(c.activeProfileId, 'fresh');
      api.configs = () async => fail('retired poll continued reading');
      old.complete(
        const ProfileCatalog(revision: '1', activeProfileId: '', profiles: []),
      );
      await tester.pump();
      expect(c.activeProfileId, 'fresh');
      expect(c.routingMode, 'global');
      expect(c.tunActive, isTrue);
      await c.saveProfile(profileId: 'fresh', name: 'Edited');
      expect(api.writes.single.revision, '2');
      await c.shutdown();
    },
  );

  testWidgets(
    'a Web conflict queues a fresh read behind an older in-flight poll',
    (tester) async {
      final api = _Api();
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      final old = Completer<ProfileCatalog?>();
      api.pendingPoll = old;
      await tester.pump(const Duration(seconds: 4));
      api.catalog = const ProfileCatalog(
        revision: '1',
        activeProfileId: '',
        profiles: [],
      );
      api.configs = () async => {'mode': 'direct'};
      await c.setMode('global');
      api.pendingPoll = null;
      old.complete(null);
      await tester.pump();
      expect(c.routingMode, 'direct');
      expect(api.catalog.revision, '1');
      await c.shutdown();
    },
  );

  testWidgets(
    'web retries a failed post-commit read and observes runtime-only changes',
    (tester) async {
      final api = _Api();
      final c = _webController(api);
      await c.connectWeb();
      await tester.pump();
      api.configs = () async => throw ApiException.timeout();
      await c.setMode('global');
      expect(api.catalog.revision, '1');
      expect(c.routingMode, 'rule');
      api.configs = () async => {
        'mode': 'global',
        'tun': {'enable': true},
      };
      await tester.pump(const Duration(seconds: 4));
      expect(c.routingMode, 'global');
      expect(c.tunActive, isTrue);
      api.catalog = const ProfileCatalog(
        revision: '2',
        activeProfileId: '',
        profiles: [],
      );
      api.configs = () async => {
        'mode': 'direct',
        'tun': {'enable': false},
      };
      await c.setTun(false);
      expect(c.routingMode, 'direct');
      expect(c.tunActive, isFalse);
      expect(api.catalog.revision, '2');
      await c.shutdown();
    },
  );

  testWidgets(
    'a 401 during a TUN write ends exactly the affected Web session',
    (tester) async {
      final api = _Api();
      final c = _webController(api);
      await c.connectWeb();
      api.patch = (_) async {
        final e = ApiException('expired', statusCode: 401);
        api.onUnauthorized!(e);
        throw e;
      };
      await c.setTun(true);
      await tester.pump(const Duration(seconds: 20));
      expect(c.webNeedsLogin, isTrue);
      expect(c.running, isFalse);
      expect(c.tunActive, isFalse);
      expect(api.closes, 1);
      await c.shutdown();
    },
  );

  testWidgets(
    'unreadable local state never boots a default profile, retry reloads it',
    (tester) async {
      final store = MemoryStore();
      store.profileSnapshot = 'not readable';
      final launcher = _Launcher([_Session()]);
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: launcher,
        storage: store,
        streams: _Streams(),
      );
      addTearDown(c.dispose);
      PlatformAdapter.lanIPv4sOverride = () async => [];
      addTearDown(() => PlatformAdapter.lanIPv4sOverride = null);
      await c.initialize();
      expect(c.initializationError, isNotNull);
      expect(c.loaded, isFalse);
      expect(launcher.attempts, 0);
      expect(store.profileSnapshot, 'not readable');
      store.profileSnapshot =
          '{"version":2,"activeProfileId":"","profiles":[]}';
      await c.initialize();
      await tester.pump();
      expect(c.loaded, isTrue);
      expect(c.initializationError, isNull);
      expect(launcher.attempts, 1);
      await c.shutdown();
    },
  );

  testWidgets(
    'a damaged catalog cannot prevent recovery of an earlier OS lease',
    (tester) async {
      final launcher = _Launcher([]);
      final store = MemoryStore()..profileSnapshot = 'corrupt';
      var checks = 0;
      var denied = true;
      final c = AppController(
        target: CoreTarget.desktop,
        launcher: launcher,
        storage: store,
        streams: _Streams(),
        writeProxy:
            ({
              required enable,
              required host,
              required port,
              fast = false,
            }) async {
              expectSync(enable, isFalse);
              checks++;
              if (denied) throw StateError('permission denied');
            },
      );
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.initializationError, contains('系统代理'));
      expect(c.proxyRestoreRequired, isTrue);
      denied = false;
      await c.initialize();
      expect(checks, 2);
      expect(c.initializationError, contains('配置库'));
      expect(c.systemProxyMayBeActive, isFalse);
      expect(launcher.attempts, 0);
      expect(store.profileSnapshot, 'corrupt');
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
    late String nativeYaml;
    late String perAppMode;
    late List<String> packages;
    late Future<void> Function(String) modeCommand;
    Completer<bool>? permission;
    Completer<void>? establishing;
    Completer<void>? readingVpn;
    late List<List<String>> appliedPackages;

    setUp(() {
      permission = null;
      establishing = null;
      readingVpn = null;
      appliedPackages = [];
      started = false;
      vpn = false;
      rejectVpn = false;
      rejectNextReload = false;
      nativeYaml = '';
      perAppMode = 'all';
      packages = [];
      modeCommand = (_) async {};
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getInstalledApps') return [];
        calls.add(call.method);
        if (call.arguments['lease'] != 'test-lease') {
          throw StateError('invalid lease');
        }
        switch (call.method) {
          case 'startCore':
            started = true;
            nativeYaml = call.arguments['yaml'] as String;
            return true;
          case 'setMode':
            expectSync(call.arguments.containsKey('yaml'), isFalse);
            await modeCommand(call.arguments['mode'] as String);
            return true;
          case 'applyConfig':
            if (rejectNextReload) {
              rejectNextReload = false;
              throw PlatformException(code: 'config', message: 'bad config');
            }
            nativeYaml = call.arguments['yaml'] as String;
            return true;
          case 'stopVpn':
            started = false;
            vpn = false;
            return true;
          case 'getVpnState':
            if (readingVpn case final read?) await read.future;
            return {
              'lease': 'test-lease',
              'epoch': 0,
              'perAppMode': perAppMode,
              'packages': packages,
              'running': started,
              if (started) 'controller': '127.0.0.1:5555',
              if (started) 'mixedPort': 7890,
              'started': started,
              'vpnActive': vpn,
              if (rejectVpn) 'error': 'VPN failed',
            };
          case 'prepareVpn':
            return await permission?.future ?? true;
          case 'setVpnEnabled':
          case 'refreshRules':
            appliedPackages.add(
              List<String>.from(call.arguments['packages'] as List),
            );
            await establishing?.future;
            if (rejectVpn) {
              throw PlatformException(code: 'vpn', message: 'VPN failed');
            }
            perAppMode = call.arguments['perAppMode'] as String;
            packages = List<String>.from(call.arguments['packages'] as List);
            if (call.method == 'setVpnEnabled') {
              vpn = call.arguments['enabled'] as bool;
            }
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
          mixedPort: 7890,
          lease: 'test-lease',
          initial: AndroidRuntime('mode: rule', null),
          settings: settings,
        );

    Future<AppController> openTablet(WidgetTester tester) async {
      final settings = AppSettings();
      final c = AppController(
        target: CoreTarget.android,
        launcher: _Launcher([session(_Api(), settings)]),
        storage: MemoryStore(),
        streams: _Streams(),
      )..settings = settings;
      addTearDown(c.dispose);
      await c.reconnect();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildCxTheme(dark: false),
          home: AppScope(
            controller: c,
            child: const Material(child: ControlView(isMobile: false)),
          ),
        ),
      );
      expect(find.text('当前未连接'), findsOneWidget);
      calls.clear();
      return c;
    }

    testWidgets(
      'tablet VPN card waits for native confirmation and ignores repeat taps',
      (tester) async {
        final c = await openTablet(tester);
        readingVpn = Completer();
        await tester.tap(find.text('连接 VPN'));
        await tester.pump();
        expect(calls, ['prepareVpn', 'setVpnEnabled', 'getVpnState']);
        expect(vpn, isTrue);
        expect(c.proxyMasterOn, isFalse);
        expect(find.text('处理中…'), findsOneWidget);
        await tester.tap(find.text('处理中…'));
        readingVpn!.complete();
        await tester.pumpAndSettle();
        expect(calls.where((m) => m == 'setVpnEnabled'), hasLength(1));
        expect(c.proxyMasterOn, isTrue);
        expect(find.text('当前已连接'), findsOneWidget);

        calls.clear();
        await tester.tap(find.text('断开 VPN'));
        await tester.pumpAndSettle();
        expect(calls, ['setVpnEnabled', 'getVpnState']);
        expect(vpn, isFalse);
        expect(c.running, isTrue);
        expect(find.text('当前未连接'), findsOneWidget);
        await c.shutdown();
      },
    );

    testWidgets(
      'a successful Android reply alone cannot light up the tablet VPN',
      (tester) async {
        final c = await openTablet(tester);
        readingVpn = Completer();
        await tester.tap(find.text('连接 VPN'));
        await tester.pump();
        expect(calls.last, 'getVpnState');
        // Android revoked the tunnel before the first state read completed.
        vpn = false;
        readingVpn!.complete();
        await tester.pumpAndSettle();
        expect(c.proxyMasterOn, isFalse);
        expect(c.toastNotifier.value?.message, contains('VPN 未成功开启'));
        expect(find.text('当前未连接'), findsOneWidget);
        await c.shutdown();
      },
    );

    testWidgets(
      'tablet VPN card stays off on denial or failure and follows revocation',
      (tester) async {
        final c = await openTablet(tester);
        permission = Completer();
        await tester.tap(find.text('连接 VPN'));
        await tester.pump();
        expect(calls, ['prepareVpn']);
        permission!.complete(false);
        await tester.pumpAndSettle();
        expect(calls, isNot(contains('setVpnEnabled')));
        expect(c.toastNotifier.value?.message, contains('VPN 权限'));
        expect(find.text('当前未连接'), findsOneWidget);

        permission = null;
        rejectVpn = true;
        calls.clear();
        await tester.tap(find.text('连接 VPN'));
        await tester.pumpAndSettle();
        expect(calls, ['prepareVpn', 'setVpnEnabled', 'getVpnState']);
        expect(c.toastNotifier.value?.message, contains('VPN failed'));
        expect(c.running, isTrue);
        expect(find.text('当前未连接'), findsOneWidget);

        rejectVpn = false;
        await tester.tap(find.text('连接 VPN'));
        await tester.pumpAndSettle();
        expect(find.text('当前已连接'), findsOneWidget);
        vpn = false;
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(c.running, isTrue);
        expect(c.proxyMasterOn, isFalse);
        expect(find.text('当前未连接'), findsOneWidget);
        await c.shutdown();
      },
    );

    testWidgets('exit checks follow native VPN changes and ignore rejection', (
      tester,
    ) async {
      final settings = AppSettings();
      final api = _Api();
      final c = AppController(
        target: CoreTarget.android,
        launcher: _Launcher([session(api, settings)]),
        storage: MemoryStore(),
        streams: _Streams(),
      )..settings = settings;
      addTearDown(c.dispose);
      await c.reconnect();
      await tester.pump();
      rejectVpn = true;
      await c.togglePower();
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true]);
      rejectVpn = false;
      await c.togglePower();
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true, false]);
      vpn = false;
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(api.exitRoutes, [true, false, true]);
      await c.shutdown();
    });

    testWidgets(
      'an attached VPN reuses verified routing before the first profile write',
      (tester) async {
        started = vpn = true;
        final api = _Api()..configs = () async => {'mode': 'direct'};
        final settings = AppSettings();
        final native = AndroidCoreSession(
          api,
          mixedPort: 7890,
          lease: 'test-lease',
          settings: settings,
        );
        final c = AppController(
          target: CoreTarget.android,
          launcher: _Launcher([native]),
          storage: MemoryStore(),
          streams: _Streams(),
        )..settings = settings;
        addTearDown(c.dispose);
        c.setForeground(false);
        await c.reconnect();
        expect(c.proxyMasterOn, isTrue);
        expect(c.routingMode, 'direct');
        expect(settings.mode, 'rule');
        await c.addLocalProfile(name: 'New', content: 'rules: []');
        expect(tryParseYamlMap(nativeYaml)!['mode'], 'direct');
        expect(settings.mode, 'rule');
        await c.shutdown();
      },
    );

    testWidgets('two controller timeouts must not stop an active VPN', (
      tester,
    ) async {
      vpn = true;
      final settings = AppSettings(proxyEnabled: true);
      final api = _Api();
      final h = _Harness(CoreTarget.android, [session(api, settings)]);
      h.store.value = settings;
      await h.core.start();
      calls.clear();
      api.version = () => Completer<String>().future;
      h.core.setForeground(false);
      for (final seconds in [5, 3, 2, 3]) {
        await tester.pump(Duration(seconds: seconds));
      }
      expect(calls, ['getVpnState', 'getVpnState']);
      expect(vpn, isTrue);
      expect(h.core.vpnActive, isTrue);
      expect(h.core.api, same(api));
      api.version = () async => 'recovered';
      await tester.pump(const Duration(seconds: 2));
      expect(h.core.version, 'recovered');
      expect(h.launcher.attempts, 1);
      expect(api.closes, 0);
      await h.core.shutdown();
    });

    testWidgets(
      'an Activity reattaches to a live VPN without restarting or prompting',
      (tester) async {
        started = vpn = true;
        final settings = AppSettings();
        final existing = AndroidCoreSession(
          _Api(),
          mixedPort: 7890,
          lease: 'test-lease',
          settings: settings,
        );
        final h = _Harness(CoreTarget.android, [existing]);
        h.store.value = settings;
        await h.core.start();
        expect(h.core.vpnActive, isTrue);
        expect(settings.proxyEnabled, isTrue);
        h.core.dispose();
        expect(calls, ['getVpnState']);
        expect(vpn, isTrue);
      },
    );

    testWidgets(
      'discarding an Activity mid-attach cannot shut down a live VPN',
      (tester) async {
        started = vpn = true;
        final pending = Completer<String>();
        final api = _Api()..version = () => pending.future;
        final existing = AndroidCoreSession(
          api,
          mixedPort: 7890,
          lease: 'test-lease',
          settings: AppSettings(),
        );
        final h = _Harness(CoreTarget.android, [existing]);
        final attach = h.core.start();
        await tester.pump();
        h.core.dispose();
        pending.complete('vTest');
        await attach;
        expect(calls, ['getVpnState']);
        expect(vpn, isTrue);
        expect(api.closes, 1);
      },
    );

    testWidgets(
      'confirmed service loss waits for foreground, then recovers once',
      (tester) async {
        final settings = AppSettings();
        final h = _Harness(CoreTarget.android, [
          session(_Api(), settings),
          session(_Api(), settings),
        ]);
        h.store.value = settings;
        await h.core.start();
        calls.clear();
        h.core.setForeground(false);
        started = false;
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(minutes: 2));
        expect(calls, ['getVpnState']);
        expect(h.core.running, isFalse);
        h.core.setForeground(true);
        h.core.setForeground(true);
        await tester.pump();
        expect(h.core.running, isTrue);
        expect(calls, ['getVpnState', 'startCore', 'getVpnState']);
        expect(h.core.vpnActive, isFalse);
        await h.core.shutdown();
      },
    );

    testWidgets('native revocation overrides a stale saved VPN preference', (
      tester,
    ) async {
      final settings = AppSettings(proxyEnabled: true);
      final h = _Harness(CoreTarget.android, [
        AndroidCoreSession(
          _Api(),
          mixedPort: 7890,
          lease: 'test-lease',
          settings: settings,
          initial: AndroidRuntime('mode: rule', null),
        ),
      ]);
      h.store.value = settings;
      await h.core.start();
      expect(calls, ['startCore', 'getVpnState']);
      expect(settings.proxyEnabled, isFalse);
      expect(h.core.vpnActive, isFalse);
      await h.core.shutdown();
    });

    testWidgets(
      'readiness failure detaches the UI without stopping the native service',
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
        await c.reconnect();
        expect(calls, isNot(contains('stopVpn')));
        expect(c.settings.proxyEnabled, isTrue);
        expect(c.coreError, 'controller failed');
        expect(c.showStartupScreen, isTrue);
        expect(started, isTrue);
        expect(c.proxyMasterOn, isFalse);
        await c.togglePower();
        expect(c.running, isTrue);
        expect(c.proxyMasterOn, isTrue);
        expect(calls.where((c) => c == 'startCore'), hasLength(2));
        await c.shutdown();
      },
    );

    test(
      'the service alone applies and restores a live VPN configuration',
      () async {
        vpn = true;
        final settings = AppSettings(proxyEnabled: true);
        final h = _Harness(CoreTarget.android, [session(_Api(), settings)]);
        h.store.value = settings;
        await h.core.start();
        expect(h.core.vpnActive, isTrue);
        calls.clear();
        var committed = 'mode: rule';
        Future<void> change(String yaml) => h.core.applyProfile(
          null,
          ProfileTransaction(
            candidate: () => yaml,
            previous: () => committed,
            commit: ([publish]) async {
              await publish!(const StagedProfile.service('test-catalog'));
              committed = yaml;
            },
          ),
        );
        await change('mode: direct');
        expect(nativeYaml, 'mode: direct');
        expect(calls, ['applyConfig']);
        calls.clear();
        rejectNextReload = true;
        await expectLater(
          change('mode: global'),
          throwsA(isA<CoreException>()),
        );
        expect(nativeYaml, 'mode: direct');
        expect(committed, nativeYaml);
        expect(calls, ['applyConfig', 'getVpnState']);
        expect(h.core.vpnActive, isTrue);
        expect(h.core.phase, CorePhase.running);
        await h.core.shutdown();
      },
    );

    testWidgets('VPN only receives the active list on explicit Save', (
      tester,
    ) async {
      final settings = AppSettings();
      final storage = _Storage();
      final c = AppController(
        target: CoreTarget.android,
        launcher: _Launcher([session(_Api(), settings)]),
        storage: storage,
        streams: _Streams(),
      )..settings = settings;
      addTearDown(c.dispose);
      await c.reconnect();
      await c.togglePower();
      expect(perAppMode, 'all');
      appliedPackages.clear();
      final apps = c.perApp;
      apps.setMode('whitelist');
      apps.toggle('a');
      apps.setMode('blacklist');
      apps.toggle('b');
      await tester.pump(const Duration(seconds: 1));
      expect(appliedPackages, isEmpty);
      expect(settings.perApp.mode, 'all');
      expect(perAppMode, 'all');

      storage.failWrites = true;
      await apps.save();
      expect(apps.dirty, isTrue);
      expect(settings.perApp.mode, 'all');
      expect(appliedPackages, isEmpty);
      expect(c.toastNotifier.value?.message, contains('保存分应用代理失败'));
      storage.failWrites = false;
      storage.writing = Completer();
      final commit = apps.save();
      c.toggleTheme();
      await tester.pump();
      expect(settings.perApp.mode, 'all');
      expect(appliedPackages, isEmpty);
      storage.writing!.complete();
      await commit;
      await c.pendingSettings;
      expect(apps.dirty, isFalse);
      expect(perAppMode, 'blacklist');
      expect(appliedPackages, [
        ['b'],
      ]);
      final saved = SettingsStore(storage)..load();
      expect(saved.value.perApp.whitelist, {'a'});
      expect(saved.value.perApp.blacklist, {'b'});
      expect(saved.value.darkMode, isTrue);

      apps.setMode('whitelist');
      apps.toggle('c');
      apps.setMode('blacklist');
      await apps.save();
      expect(settings.perApp.whitelist, {'a', 'c'});
      expect(appliedPackages, hasLength(1));
      apps.setMode('whitelist');
      await apps.save();
      expect(perAppMode, 'whitelist');
      expect(packages, ['a', 'c']);
      apps.setMode('all');
      expect(perAppMode, 'whitelist');
      await apps.save();
      await apps.save();
      expect(perAppMode, 'all');
      expect(appliedPackages, [
        ['b'],
        ['a', 'c'],
        [],
      ]);
      await c.shutdown();
    });

    testWidgets('a late settings write cannot silently change per-app rules', (
      tester,
    ) async {
      final storage = _Storage()..writing = Completer();
      final c = AppController(target: CoreTarget.android, storage: storage);
      addTearDown(c.dispose);
      final apps = c.perApp;
      apps.setMode('blacklist');
      apps.toggle('mail');
      final save = apps.save();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await save;
      expect(c.toastNotifier.value?.message, contains('超时'));
      expect(apps.saving, isFalse);
      expect(apps.dirty, isTrue);
      storage.writing!.complete();
      await c.pendingSettings;
      expect(c.settings.perApp.mode, 'all');
      final restored = SettingsStore(storage)..load();
      expect(restored.value.perApp.mode, 'all');
      expect(restored.value.perApp.blacklist, isEmpty);
      expect(apps.selected, {'mail'});
      await apps.save();
      expect(c.settings.perApp.blacklist, {'mail'});
      expect(apps.dirty, isFalse);
    });

    testWidgets('a rejected VPN refresh can be retried without another edit', (
      tester,
    ) async {
      final c = await openTablet(tester);
      await c.togglePower();
      c.setTab('perapp');
      final apps = c.perApp;
      apps.setMode('whitelist');
      apps.toggle('notes');
      calls.clear();
      rejectVpn = true;
      await apps.save();
      expect(c.settings.perApp.selected, {'notes'});
      expect(perAppMode, 'all');
      expect(apps.dirty, isTrue);
      expect(c.toastNotifier.value?.message, contains('VPN 仍在使用旧规则'));
      c.setTab('control');
      c.setTab('perapp');
      await tester.pump();
      expect(apps.dirty, isTrue);
      expect(calls.where((m) => m == 'refreshRules'), hasLength(1));
      rejectVpn = false;
      await apps.save();
      expect(apps.dirty, isFalse);
      expect(perAppMode, 'whitelist');
      expect(packages, ['notes']);
      expect(calls.where((m) => m == 'refreshRules'), hasLength(2));
      expect(c.toastNotifier.value?.message, '已保存分应用代理');
      await c.shutdown();
    });

    testWidgets(
      'VPN activation uses saved selections and queues an explicit edit once',
      (tester) async {
        final settings = AppSettings();
        final c = AppController(
          target: CoreTarget.android,
          launcher: _Launcher([session(_Api(), settings)]),
          storage: MemoryStore(),
          streams: _Streams(),
        )..settings = settings;
        addTearDown(c.dispose);
        await c.reconnect();
        final apps = c.perApp;
        apps.setMode('whitelist');
        apps.toggle('a');
        await apps.save();
        expect(appliedPackages, isEmpty);
        expect(vpn, isFalse);
        apps.toggle('b');
        establishing = Completer();
        final start = c.togglePower();
        await tester.pump();
        expect(appliedPackages, [
          ['a'],
        ]);
        final commit = apps.save();
        await tester.pump();
        expect(appliedPackages, [
          ['a'],
        ]);
        establishing!.complete();
        await start;
        await commit;
        await tester.pump();
        expect(appliedPackages, [
          ['a'],
          ['a', 'b'],
        ]);
        expect(settings.perApp.selected, {'a', 'b'});
        expect(c.proxyMasterOn, isTrue);
        await c.shutdown();
      },
    );

    test(
      'mode writes never smuggle the next profile past the native reload',
      () async {
        const previous = 'mode: rule\nrules: ["MATCH,DIRECT"]';
        final settings = AppSettings();
        final api = _Api()
          ..configs = () async => {
            'mode': tryParseYamlMap(nativeYaml)?['mode'],
          };
        final native = AndroidCoreSession(
          api,
          mixedPort: 7890,
          lease: 'test-lease',
          initial: AndroidRuntime(previous, null),
          settings: settings,
        );
        final storage = MemoryStore();
        final c =
            AppController(
                target: CoreTarget.android,
                launcher: _Launcher([native]),
                storage: storage,
                streams: _Streams(),
              )
              ..settings = settings
              ..profiles = [
                Profile(
                  id: 'a',
                  name: 'a',
                  rawYaml: previous,
                  updatedAt: DateTime(2026),
                ),
                Profile(
                  id: 'b',
                  name: 'b',
                  rawYaml: 'rules: ["MATCH,REJECT"]',
                  updatedAt: DateTime(2026),
                ),
              ]
              ..activeProfileId = 'a';
        addTearDown(c.dispose);
        await c.reconnect();
        calls.clear();
        final applied = Completer<void>();
        final pending = Completer<void>();
        modeCommand = (mode) async {
          applied.complete();
          await pending.future;
        };
        final mode = c.setMode('global');
        final selection = c.selectProfile('b');
        await applied.future;
        expect(c.activeProfileId, 'a');
        expect(tryParseYamlMap(nativeYaml)!['rules'], ['MATCH,DIRECT']);
        pending.complete();
        await Future.wait([mode, selection]);
        final finalYaml = nativeYaml;
        expect(c.activeProfileId, 'b');
        expect(tryParseYamlMap(finalYaml)!['rules'], ['MATCH,REJECT']);
        expect(tryParseYamlMap(finalYaml)!['mode'], 'global');
        expect(calls, ['setMode', 'applyConfig']);
        expect(api.clears, 2);
        modeCommand = (_) async =>
            throw PlatformException(code: 'mode', message: 'rejected');
        await c.setMode('rule');
        expect(nativeYaml, finalYaml);
        expect(c.routingMode, 'global');
        expect(c.settings.mode, 'global');
        expect(api.clears, 2);

        await c.shutdown();
      },
    );

    testWidgets(
      'a lost Android mode result is checked after the native queue drains',
      (tester) async {
        final settings = AppSettings();
        final api = _Api()
          ..configs = () async => {
            'mode': tryParseYamlMap(nativeYaml)?['mode'],
          };
        final store = MemoryStore();
        final c = AppController(
          target: CoreTarget.android,
          launcher: _Launcher([session(api, settings)]),
          storage: store,
          streams: _Streams(),
        )..settings = settings;
        addTearDown(c.dispose);
        await c.reconnect();
        await tester.pump();
        calls.clear();
        final pending = Completer<void>();
        modeCommand = (mode) async {
          nativeYaml = 'mode: $mode';
          await pending.future;
          throw PlatformException(code: 'lost_reply');
        };
        final changing = c.setMode('direct');
        await tester.pump();
        await c.fetchConfigs();
        expect(c.routingMode, 'rule');
        expect(settings.mode, 'rule');
        pending.complete();
        await changing;
        expect(calls, ['setMode', 'getVpnState']);
        expect(c.routingMode, 'direct');
        expect(settings.mode, 'direct');
        expect(jsonDecode(store.settingsSnapshot!)['mode'], 'direct');
        await c.shutdown();
      },
    );

    testWidgets(
      'a failed mode readback cancels old writes but allows native reattachment',
      (tester) async {
        final settings = AppSettings();
        final old = session(_Api(), settings);
        final next = session(_Api(), settings);
        final h = _Harness(CoreTarget.android, [old, next]);
        h.store.value = settings;
        await h.core.start();
        modeCommand = (_) async {
          started = false;
          throw PlatformException(code: 'lost_reply');
        };
        await Future.wait([h.core.setMode('direct'), h.core.setMode('global')]);
        expect(h.core.running, isFalse);
        expect(settings.mode, 'rule');
        expect(calls.where((m) => m == 'setMode'), hasLength(1));
        await tester.pump(const Duration(seconds: 2));
        expect(h.core.api, same(next.api));
        expect(h.launcher.attempts, 2);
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
      vpn = true;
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
      'detaching mid native VPN switch still persists the applied state',
      (tester) async {
        final storage = MemoryStore();
        final settings = AppSettings();
        final native = session(_Api(), settings);
        final c = AppController(
          target: CoreTarget.android,
          launcher: _Launcher([native]),
          storage: storage,
          streams: _Streams(),
        )..settings = settings;
        await c.reconnect();
        expect(c.proxyMasterOn, isFalse);
        establishing = Completer();
        final switching = c.togglePower();
        await tester.pump();
        expect(calls.last, 'setVpnEnabled');
        c.dispose();
        establishing!.complete();
        await switching;
        await tester.pump();
        final saved =
            jsonDecode(storage.settingsSnapshot!) as Map<String, dynamic>;
        expect(saved['proxyEnabled'], isTrue);
        expect(settings.proxyEnabled, isTrue);
      },
    );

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
