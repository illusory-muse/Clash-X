import 'dart:async';

import 'package:clashx/client/runtime_snapshot.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/models/profile_catalog.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/state/core/core_launcher.dart';
import 'package:clashx/state/core/core_lifecycle.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/features/profile_library.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:clashx/state/features/web_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

ProfileCatalog _catalog(String revision) =>
    ProfileCatalog(revision: revision, activeProfileId: '', profiles: const []);

RuntimeSnapshot _snapshot(String revision, String mode) => RuntimeSnapshot(
  host: RuntimeHost.web,
  version: (sessionId: 'web', sequence: 0),
  revision: revision,
  mode: mode,
  mixedPort: 7890,
  tunEnabled: false,
  unifiedDelay: false,
  lanIps: const [],
);

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://localhost', secret: '');

  String revision = '0';
  String mode = 'rule';
  int writes = 0;
  int reads = 0;
  int diffs = 0;
  bool diffResult = false;
  ApiException? diffError;
  Completer<RuntimeSnapshot>? read;
  Completer<ProfileCatalog?>? poll;
  ApiException? writeError;

  @override
  Future<String> getVersion() async => 'test';

  @override
  Future<ProfileCatalog?> getProfiles({String? revision}) async {
    if (poll != null) return poll!.future;
    return revision == this.revision ? null : _catalog(this.revision);
  }

  @override
  Future<bool> runtimeDiff({
    required String revision,
    required String profileId,
    required String payload,
  }) async {
    diffs++;
    if (diffError case final error?) throw error;
    if (revision != this.revision) throw ApiException('stale', statusCode: 409);
    return diffResult;
  }

  @override
  Future<RuntimeSnapshot> getSnapshot() async {
    reads++;
    if (read != null) return read!.future;
    return _snapshot(revision, mode);
  }

  @override
  Future<String> patchRuntime(
    Map<String, dynamic> patch, {
    required String revision,
  }) async {
    writes++;
    if (writeError case final error?) throw error;
    if (revision != this.revision) throw ApiException('stale', statusCode: 409);
    mode = patch['mode'] as String;
    return this.revision = '${int.parse(revision) + 1}';
  }
}

class _Launcher extends CoreLauncher {
  _Launcher(this.api);
  final _Api api;

  @override
  Future<CoreSession> prepare({
    required CoreTarget target,
    required AppSettings settings,
    required Profile? profile,
    required bool elevated,
  }) async => WebCoreSession(api);
}

void main() {
  late _Api api;
  late CoreLifecycle core;
  late ProfileLibrary profiles;
  late WebRuntime web;
  late List<String> observed;
  late int unavailable;

  setUp(() async {
    api = _Api();
    observed = [];
    unavailable = 0;
    profiles = ProfileLibrary(
      storage: MemoryStore(),
      applyActiveProfile: (_, _) => fail('unexpected local apply'),
      onChanged: () {},
      onToast: fail,
      commitRemote: (_, _) => fail('unexpected profile write'),
    );
    core = CoreLifecycle(
      target: CoreTarget.web,
      settings: SettingsStore(MemoryStore()),
      profile: () => null,
      onChanged: () {},
      onError: fail,
      onWebProfiles: profiles.connect,
      launcher: _Launcher(api),
    );
    web = WebRuntime(
      core: core,
      profiles: profiles,
      applyLive: (snapshot) => observed.add(snapshot.mode),
      onUnavailable: () => unavailable++,
      onProfileChanged: () async {},
      onError: (_) {},
      diagnostic: (_) {},
    );
    addTearDown(core.dispose);
    await core.start();
  });

  test('an older failed refresh cannot retire a newer snapshot', () async {
    final old = api.read = Completer<RuntimeSnapshot>();
    final previous = web.refreshSnapshot();
    api.read = null;
    api.mode = 'global';
    await web.refreshSnapshot();
    old.completeError(ApiException.timeout());
    await previous;
    expect(observed, ['global']);
    expect(unavailable, 0);
  });

  test(
    'a pending poll and foreground refresh share a single snapshot',
    () async {
      await web.refreshSnapshot();
      final pending = api.poll = Completer<ProfileCatalog?>();
      final poll = web.sync();
      final refresh = web.refreshSnapshot();
      api.mode = 'direct';
      pending.complete(null);
      await Future.wait([poll, refresh]);
      expect(observed, ['rule', 'direct']);
      expect(api.reads, 2);
    },
  );

  test('a catalog sync supersedes a snapshot-only read', () async {
    await web.refreshSnapshot();
    final snapshotRead = api.read = Completer<RuntimeSnapshot>();
    final refresh = web.refreshSnapshot();
    api.read = null;
    final pendingPoll = api.poll = Completer<ProfileCatalog?>();
    final sync = web.sync();
    api.revision = '1';
    api.poll = null;
    pendingPoll.complete(_catalog('1'));
    await sync;
    snapshotRead.complete(_snapshot('0', 'rule'));
    await refresh;
    expect(profiles.revision, '1');
    expect(web.snapshotUnavailable, isFalse);
  });

  test('an older read cannot clear uncertainty after a lost write', () async {
    await web.refreshSnapshot();
    final old = api.read = Completer<RuntimeSnapshot>();
    final pending = web.refreshSnapshot();
    api.writeError = ApiException.timeout();
    await Future.wait([
      web.change({'mode': 'global'}),
      web.change({'mode': 'direct'}),
    ]);
    old.complete(_snapshot('0', 'rule'));
    await pending;
    expect(web.snapshotUnavailable, isTrue);
    expect(unavailable, 1);
    expect(api.writes, 1);
    expect(observed, ['rule']);
    api.read = null;
    api.revision = '1';
    api.mode = 'global';
    await web.sync();
    expect(api.writes, 1);
    expect(web.snapshotUnavailable, isFalse);
    expect(profiles.revision, '1');
    expect(observed, ['rule', 'global']);
  });

  test('a failed read survives a second failure with a 204 catalog', () async {
    for (var i = 0; i < 2; i++) {
      final failed = api.read = Completer<RuntimeSnapshot>();
      final reading = i == 0 ? web.refreshSnapshot() : web.sync();
      await Future<void>.delayed(Duration.zero);
      failed.completeError(ApiException.timeout());
      await reading;
    }
    expect(unavailable, 1);
    expect(web.snapshotUnavailable, isTrue);
    api.read = null;
    await web.sync();
    expect(observed, ['rule']);
    expect(web.snapshotUnavailable, isFalse);
  });

  test(
    'an HTTP timeout blocks queued changes until a fresh snapshot',
    () async {
      await web.refreshSnapshot();
      api.writeError = ApiException('timeout', statusCode: 408);
      await Future.wait([
        web.change({'mode': 'global'}),
        web.change({'mode': 'direct'}),
      ]);
      expect(api.writes, 1);
      expect(web.snapshotUnavailable, isTrue);
      api.writeError = null;
      await web.sync();
      expect(web.snapshotUnavailable, isFalse);
      await web.change({'mode': 'direct'});
      expect(api.writes, 2);
      expect(observed.last, 'direct');
    },
  );

  test('hiding invalidates a read even if the revision is unchanged', () async {
    final old = api.read = Completer<RuntimeSnapshot>();
    final pending = web.refreshSnapshot();
    core.setForeground(false);
    web.pauseSync();
    api.read = null;
    core.setForeground(true);
    api.mode = 'global';
    await web.refreshSnapshot();
    old.complete(_snapshot('0', 'direct'));
    await pending;
    expect(observed, ['global']);
  });

  test('a failed post-write GET blocks a second write even on 4xx', () async {
    await web.refreshSnapshot();
    final lost = api.read = Completer<RuntimeSnapshot>();
    final write = web.change({'mode': 'direct'});
    await Future<void>.delayed(Duration.zero);
    lost.completeError(ApiException('missing snapshot', statusCode: 404));
    await write;
    expect(web.snapshotUnavailable, isTrue);
    expect(profiles.revision, '0');
    await web.change({'mode': 'global'});
    expect(api.writes, 1);
    api.read = null;
    await web.sync();
    expect(profiles.revision, '1');
    expect(observed, ['rule', 'direct']);
    expect(web.snapshotUnavailable, isFalse);
  });

  test('a conflict reconciles without replaying the requested mode', () async {
    await web.refreshSnapshot();
    api.revision = '1';
    api.mode = 'global';
    await web.change({'mode': 'direct'});
    expect(api.writes, 1);
    expect(profiles.revision, '1');
    expect(observed, ['rule', 'global']);
    expect(web.snapshotUnavailable, isFalse);
  });
  test(
    'runtimeMatches fails closed on API errors and stale revisions',
    () async {
      await web.refreshSnapshot();
      api.diffResult = true;
      expect(
        await web.runtimeMatches(profileId: 'p', yaml: 'rules: []'),
        isTrue,
      );
      expect(api.diffs, 1);
      api.diffError = ApiException.timeout();
      expect(
        await web.runtimeMatches(profileId: 'p', yaml: 'rules: []'),
        isFalse,
      );
      api.diffError = null;
      api.diffResult = false;
      expect(
        await web.runtimeMatches(profileId: 'p', yaml: 'rules: []'),
        isFalse,
      );
    },
  );
}
