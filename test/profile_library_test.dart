import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clashx/models/models.dart';
import 'package:clashx/models/profile_catalog.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/services/subscription.dart';
import 'package:clashx/state/core/operation_queue.dart';
import 'package:clashx/state/features/profile_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_store.dart';

const _direct = 'rules: ["MATCH,DIRECT"]';
const _reject = 'rules: ["MATCH,REJECT"]';
String _catalog(List<Object?> profiles, {String active = 'a'}) =>
    jsonEncode({'version': 2, 'activeProfileId': active, 'profiles': profiles});

Profile _subscription(String id) => Profile(
  id: id,
  name: id,
  url: 'https://example.invalid/$id',
  rawYaml: id == 'a' ? _direct : 'rules: ["DOMAIN,b.invalid,DIRECT"]',
  updatedAt: DateTime(2026),
);

class _Store extends MemoryStore {
  int writes = 0;
  bool rejectOnce = false;
  Completer<void>? writing;
  Completer<void>? release;

  @override
  Future<void> replaceProfiles(
    String snapshot, [
    PublishStagedProfile? publish,
  ]) async {
    writes++;
    writing?.complete();
    await release?.future;
    if (rejectOnce) {
      rejectOnce = false;
      throw StateError('storage failed');
    }
    await super.replaceProfiles(snapshot, publish);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProfileLibrary library;
  late _Store storage;
  late List<String> errors;
  late List<String?> applied;
  late Future<String> Function(String url) fetch;
  late Future<void> Function(Profile? profile) apply;

  late int notifications;

  ProfileLibrary native(
    KeyValueStore store, {
    CoreOperationQueue? operations,
  }) => ProfileLibrary(
    operations: operations,
    storage: store,
    onChanged: () => notifications++,
    onToast: errors.add,
    fetch: (url) => fetch(url),
    applyActiveProfile: (profile, commit) async {
      applied.add(profile?.id);
      await apply(profile);
      await commit();
    },
  );

  setUp(() {
    storage = _Store();
    errors = [];
    applied = [];
    notifications = 0;
    fetch = (_) async => _reject;
    apply = (_) async {};
    storage.profileSnapshot = _catalog([
      _subscription('a'),
      _subscription('b'),
    ]);
    library = native(storage)..load();
  });

  test(
    'a missing native catalog ignores preference records without modifying them',
    () async {
      final dir = await Directory.systemTemp.createTemp('cx-empty-catalog-');
      PlatformAdapter.dataDirOverride = dir.path;
      addTearDown(() async {
        PlatformAdapter.dataDirOverride = null;
        await dir.delete(recursive: true);
      });
      final unrelated = {
        'cx_profiles_v1': jsonEncode([_subscription('stale')]),
        'cx_active_profile_v1': 'stale',
      };
      SharedPreferences.setMockInitialValues(unrelated);
      final store = KeyValueStore();
      await store.load();
      final empty = native(store)..load();
      expect(empty.profiles, isEmpty);
      expect(empty.activeProfileOrNull, isNull);
      expect(await dir.list().isEmpty, isTrue);
      await empty.addLocal(name: 'new', content: _direct);
      final prefs = await SharedPreferences.getInstance();
      for (final entry in unrelated.entries) {
        expect(prefs.getString(entry.key), entry.value);
      }
      await store.load();
      expect((native(store)..load()).profiles.single.name, 'new');
    },
  );

  test('mixed snapshot damage is visible, read-only and recoverable', () async {
    final good = _subscription('a').toJson();
    storage.profileSnapshot = _catalog([
      good,
      {...good, 'id': 'bad', 'updatedAt': 12},
    ]);
    final original = storage.profileSnapshot;
    final damaged = native(storage);
    expect(damaged.load, throwsA(isA<CoreException>()));
    expect(damaged.loadError, contains('写入已暂停'));
    expect(damaged.profiles.single.id, 'a');
    expect(damaged.activeProfileOrNull?.rawYaml, _direct);
    fetch = (_) async => fail('should not download into a damaged library');
    await expectLater(
      damaged.addLocal(name: 'n', content: 'mode: rule'),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      damaged.save(profileId: 'a', name: 'rename'),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      damaged.addUrl(name: 'n', url: 'https://example.invalid'),
      throwsA(isA<CoreException>()),
    );
    await damaged.delete('a');
    expect(await damaged.update('a'), isFalse);
    expect(storage.profileSnapshot, original);
    expect(storage.writes, 0);
    expect(applied, isEmpty);
    storage.profileSnapshot = _catalog([good]);
    damaged.load();
    expect(damaged.loadError, isNull);
    await damaged.save(profileId: 'a', name: 'recovered');
    expect(storage.writes, 1);
    expect(damaged.activeProfileOrNull?.name, 'recovered');
  });

  test('unsupported catalog versions are never loaded or rewritten', () async {
    for (final version in [1, 3]) {
      final raw = jsonEncode({
        'version': version,
        'activeProfileId': 'a',
        'profiles': [_subscription('a')],
      });
      storage.profileSnapshot = raw;
      expect(library.load, throwsA(isA<CoreException>()));
      expect(library.profiles, isEmpty);
      expect(library.activeProfileOrNull, isNull);
      await expectLater(
        library.addLocal(name: 'new', content: _direct),
        throwsA(isA<CoreException>()),
      );
      expect(storage.profileSnapshot, raw);
    }
    expect(storage.writes, 0);
  });

  test(
    'malformed snapshots block writes and do not disclose source data',
    () async {
      final good = _subscription('a').toJson();
      for (final raw in [
        '',
        '[]',
        'null',
        'broken',
        '{"secret":"do-not-leak",',
        _catalog([good, good]),
        _catalog([good], active: 'z'),
        jsonEncode({
          'version': 2,
          'profiles': [good],
        }),
        _catalog([]),
      ]) {
        storage.profileSnapshot = raw;
        final read = native(storage);
        expect(read.load, throwsA(isA<CoreException>()));
        expect(read.loadError, isNot(contains('do-not-leak')));
        expect(read.find('b'), isNull);
        await expectLater(
          read.addLocal(name: '', content: 'rules: []'),
          throwsA(isA<CoreException>()),
        );
        expect(storage.profileSnapshot, raw);
      }
      expect(storage.writes, 0);
    },
  );

  test('a missing active profile is not silently replaced', () async {
    storage.profileSnapshot = _catalog([
      _subscription('a'),
      _subscription('b'),
    ], active: 'missing');
    expect(library.load, throwsA(isA<CoreException>()));
    expect(library.profiles, hasLength(2));
    expect(library.activeProfileOrNull, isNull);
    await library.select('a');
    expect(errors.single, contains('写入已暂停'));
    expect(storage.writes, 0);
  });

  test('a library with no active selection keeps all profiles', () async {
    storage.profileSnapshot = _catalog([
      _subscription('a'),
      _subscription('b'),
    ], active: '');
    final read = native(storage)..load();
    expect(read.loadError, isNull);
    expect(read.activeProfileId, isEmpty);
    expect(read.activeProfileOrNull, isNull);
    expect(read.profiles.map((p) => p.id), ['a', 'b']);
  });

  test('clearing the active profile preserves every profile', () async {
    await library.clearActive();
    expect(library.activeProfileId, isEmpty);
    expect(library.activeProfileOrNull, isNull);
    expect(library.profiles.map((p) => p.id), ['a', 'b']);
    expect(applied, [null]);
    expect(storage.writes, 1);
    expect(notifications, 1);
    final reloaded = native(storage)..load();
    expect(reloaded.activeProfileId, isEmpty);
    expect(reloaded.activeProfileOrNull, isNull);
    expect(reloaded.profiles.map((p) => p.id), ['a', 'b']);
    await library.clearActive();
    expect(storage.writes, 1);
    expect(applied, [null]);
  });

  test(
    'a pending write exposes neither next selection nor next list until durable',
    () async {
      storage.writing = Completer();
      storage.release = Completer();
      final before = storage.profileSnapshot;
      final add = library.addLocal(name: 'new', content: 'mode: rule');
      await storage.writing!.future;
      expect(library.activeProfileId, 'a');
      expect(library.profiles, hasLength(2));
      expect(storage.profileSnapshot, before);
      expect(notifications, 0);
      expect(library.load, throwsA(isA<CoreException>()));
      expect(library.pauseWrites, throwsA(isA<CoreException>()));
      storage.release!.complete();
      await add;
      expect(storage.writes, 1);
      expect(notifications, 1);
      expect(storage.profileSnapshot, isNot(before));
      final reloaded = native(storage)..load();
      expect(reloaded.activeProfileOrNull?.name, 'new');
      expect(reloaded.profiles, hasLength(3));
    },
  );

  test(
    'desktop exit fences downloads and edits until a failed exit resumes',
    () async {
      final pending = Completer<String>();
      fetch = (_) => pending.future;
      final update = library.update('a');
      library.pauseWrites();
      await expectLater(
        library.save(profileId: 'b', name: 'blocked'),
        throwsA(isA<CoreException>()),
      );
      library.resumeWrites();
      pending.complete(_reject);
      expect(await update, isFalse);
      expect(storage.writes, 0);
      expect(library.updatingProfiles, isEmpty);
      await library.save(profileId: 'b', name: 'resumed');
      expect(library.find('b')!.name, 'resumed');
    },
  );

  test(
    'a late commit callback cannot publish into another transaction',
    () async {
      late Future<void> Function() stale;
      final rejected = ProfileLibrary(
        storage: storage,
        onChanged: () {},
        onToast: fail,
        applyActiveProfile: (_, commit) async {
          stale = commit;
        },
      )..load();
      await expectLater(
        rejected.save(profileId: 'a', rawYaml: _reject),
        throwsA(isA<CoreException>()),
      );
      await library.save(profileId: 'a', name: 'newer');
      await expectLater(stale(), throwsStateError);
      await expectLater(
        rejected.save(profileId: 'b', name: 'late'),
        throwsA(isA<CoreException>()),
      );
      expect(storage.writes, 1);
      expect((native(storage)..load()).activeProfileOrNull?.name, 'newer');
    },
  );

  test(
    'native snapshot survives restart and rejects a stale or damaged file',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'profile-library-test-',
      );
      PlatformAdapter.dataDirOverride = dir.path;
      addTearDown(() async {
        PlatformAdapter.dataDirOverride = null;
        await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final file = File('${dir.path}/profiles-v2.json');
      await file.writeAsString(storage.profileSnapshot!);
      Future<ProfileLibrary> open() async {
        final store = KeyValueStore();
        await store.load();
        return native(store)..load();
      }

      final first = await open();
      final stale = await open();
      expect(await file.readAsString(), storage.profileSnapshot);
      await first.select('b');
      expect(first.activeProfileId, 'b');
      final snapshot = await file.readAsString();
      expect((await open()).activeProfileId, 'b');
      await expectLater(
        stale.save(profileId: 'a', name: 'late'),
        throwsStateError,
      );
      expect(await file.readAsString(), snapshot);
      await file.writeAsString('broken');
      await expectLater(
        first.save(profileId: 'a', name: 'edit'),
        throwsStateError,
      );
      await expectLater(open(), throwsA(isA<CoreException>()));
      expect(await file.readAsString(), 'broken');
      await file.writeAsBytes([0xff]);
      await expectLater(open(), throwsFormatException);
      expect(await file.readAsBytes(), [0xff]);
    },
  );

  test(
    'a service receives a private staged file and owns the only publication',
    () async {
      final dir = await Directory.systemTemp.createTemp('cx-profile-stage-');
      PlatformAdapter.dataDirOverride = dir.path;
      addTearDown(() async {
        PlatformAdapter.dataDirOverride = null;
        await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final store = KeyValueStore();
      await store.load();
      const saved = '{"version":2,"activeProfileId":"","profiles":[]}';
      final file = File('${dir.path}/profiles-v2.json');
      await store.replaceProfiles(saved, (stage) async {
        final staged = File(stage.path);
        expect(await staged.readAsString(), saved);
        expect(await file.exists(), isFalse);
        if (!Platform.isWindows) expect((await staged.stat()).mode & 0x3f, 0);
        await staged.rename(file.path);
      });
      expect(store.profileSnapshot, saved);
      await expectLater(
        store.replaceProfiles('invalid', (stage) async {
          expect(await File(stage.path).exists(), isTrue);
          throw CoreException('rejected');
        }),
        throwsA(isA<CoreException>()),
      );
      expect(await file.readAsString(), saved);
      expect(store.profileSnapshot, saved);
      expect((await dir.list().single).path, file.path);
    },
  );

  test(
    'a lost service reply is accepted only after a proven catalog rename',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'cx-profile-reconcile-',
      );
      PlatformAdapter.dataDirOverride = dir.path;
      addTearDown(() async {
        PlatformAdapter.dataDirOverride = null;
        await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final store = KeyValueStore();
      await store.load();
      final file = File('${dir.path}/profiles-v2.json');
      const saved = '{"version":2,"activeProfileId":"","profiles":[]}';
      Future<void> lostReply(StagedProfile stage) async {
        await File(stage.path).rename(file.path);
        throw CoreException('lost reply');
      }

      await store.replaceProfiles(saved, lostReply);
      expect(store.profileSnapshot, saved);
      expect(await file.readAsString(), saved);
      // The same bytes were already present. They prove nothing about a
      // reapply, even if the staged file was consumed.
      await expectLater(
        store.replaceProfiles(saved, lostReply),
        throwsA(isA<CoreException>()),
      );
      await expectLater(
        store.replaceProfiles('different', (stage) async {
          await File(stage.path).delete();
          throw CoreException('lost reply');
        }),
        throwsA(isA<CoreException>()),
      );
      expect(store.profileSnapshot, saved);
      expect((await dir.list().single).path, file.path);
    },
  );

  test(
    'identical native YAML only reapplies when trust policy changes',
    () async {
      await library.save(profileId: 'b', rawYaml: _direct);
      await library.select('b');
      expect(applied, isEmpty);
      expect((native(storage)..load()).activeProfileId, 'b');
      await library.addLocal(name: 'local', content: _direct);
      expect(applied, [library.activeProfileId]);
      await library.select('a');
      expect(applied.last, 'a');
      expect(applied, hasLength(2));
    },
  );

  test(
    'HTTP 200 error bodies never replace active or inactive records',
    () async {
      final original = storage.profileSnapshot;
      for (final body in [
        '{"code":403,"message":"expired"}',
        'error: expired',
        'rules: []',
        'proxies: [404]',
      ]) {
        fetch = (_) async => body;
        await expectLater(
          library.addUrl(name: '', url: 'https://example.invalid'),
          throwsA(isA<SubscriptionFetchException>()),
        );
        expect(await library.update('a'), isFalse);
        expect(await library.update('b'), isFalse);
        await library.updateAll();
        await expectLater(
          library.save(profileId: 'b', rawYaml: body),
          throwsFormatException,
        );
        expect(storage.profileSnapshot, original);
        expect(library.activeProfileOrNull!.rawYaml, _direct);
        expect(library.profiles.last.rawYaml, contains('b.invalid'));
      }
      expect(storage.writes, 0);
      expect(applied, isEmpty);
    },
  );

  test(
    'a rejected selection never publishes or reapplies stale YAML',
    () async {
      final applying = Completer<void>();
      final started = Completer<void>();
      apply = (profile) async {
        if (profile?.id == 'b') {
          started.complete();
          await applying.future;
        }
      };
      final select = library.select('b');
      await started.future;
      expect(library.activeProfileId, 'a');
      expect(storage.writes, 0);
      expect(notifications, 0);
      final edit = library.save(
        profileId: 'a',
        name: 'renamed',
        rawYaml: _reject,
      );
      applying.completeError(CoreException('bad config'));
      await Future.wait([select, edit]);
      expect(applied, ['b', 'a']);
      expect(storage.writes, 1);
      expect(notifications, 1);
      expect(errors.single, contains('bad config'));
      library.load();
      expect(library.activeProfileId, 'a');
      expect(library.activeProfileOrNull!.name, 'renamed');
    },
  );

  test(
    'failed publication never rewrites the old snapshot or exposes a staged import',
    () async {
      final initial = storage.profileSnapshot;
      storage.rejectOnce = true;
      await expectLater(
        library.addLocal(name: 'new', content: 'rules: []'),
        throwsStateError,
      );
      expect(applied, hasLength(1));
      expect(storage.writes, 1);
      expect(storage.profileSnapshot, initial);
      expect(notifications, 0);
      expect(library.profiles.map((p) => p.id), ['a', 'b']);
      expect(library.activeProfileId, 'a');
      library.load();
      expect(library.profiles.map((p) => p.id), ['a', 'b']);
      expect(library.activeProfileId, 'a');
      await library.select('b');
      expect(applied.last, 'b');
      expect(storage.writes, 2);
      expect(notifications, 1);
    },
  );

  test(
    'profile details persist without changing selection or reloading YAML',
    () async {
      final original = library.activeProfileOrNull!;
      final downloads = <String>[];
      fetch = (url) async {
        downloads.add(url);
        return _reject;
      };
      const address = 'https://example.invalid/new?token=demo%2Bvalue';
      await library.save(profileId: 'a', name: '  我的配置 ', url: ' $address ');
      await library.save(profileId: 'b', name: '备用');
      library.load();
      final saved = library.activeProfileOrNull!;
      expect(saved.id, original.id);
      expect(saved.name, '我的配置');
      expect(saved.url, address);
      expect(saved.rawYaml, original.rawYaml);
      expect(library.profiles.last.name, '备用');
      expect(downloads, isEmpty);
      expect(applied, isEmpty);
      expect(await library.update('a'), isTrue);
      expect(downloads, [address]);
      expect(applied, ['a']);
    },
  );

  test(
    'saving an identical subscription persists a fresh timestamp only',
    () async {
      final original = library.activeProfileOrNull!;
      fetch = (_) async => original.rawYaml;
      final start = DateTime.now();
      await library.saveSubscription(original);
      library.load();
      final saved = library.activeProfileOrNull!;
      expect(saved.updatedAt.isBefore(start), isFalse);
      expect(saved.toJson(), {
        ...original.toJson(),
        'updatedAt': saved.updatedAt.toIso8601String(),
      });
      expect(storage.writes, 1);
      expect(applied, isEmpty);
    },
  );

  test(
    'a rejected download and edit leave no partial metadata or timestamp',
    () async {
      final original = library.activeProfileOrNull!;
      final before = storage.profileSnapshot;
      apply = (_) async => throw CoreException('rejected');
      for (final body in ['error: expired', _reject]) {
        fetch = (_) async => body;
        await expectLater(
          library.saveSubscription(
            original,
            name: 'new',
            url: 'https://example.invalid/new',
          ),
          throwsA(isA<Exception>()),
        );
        expect(library.updatingProfiles, isEmpty);
        expect(storage.profileSnapshot, before);
        expect(library.activeProfileOrNull, same(original));
      }
      expect(applied, ['a']);
    },
  );

  test(
    'an edit waits outside the queue and cannot overwrite a later rename',
    () async {
      final original = library.activeProfileOrNull!;
      final download = Completer<String>();
      fetch = (_) => download.future;
      final saving = library.saveSubscription(
        original,
        name: 'new',
        url: 'https://example.invalid/new',
      );
      expect(await library.update('a'), isFalse);
      await library.save(profileId: 'a', name: 'later');
      final before = storage.profileSnapshot;
      download.complete(_reject);
      await expectLater(saving, throwsA(isA<CoreException>()));
      expect(storage.profileSnapshot, before);
      expect(library.updatingProfiles, isEmpty);
      expect(applied, isEmpty);
    },
  );

  test(
    'invalid metadata and file replacements do not change the profile',
    () async {
      final before = storage.profileSnapshot;
      await expectLater(
        library.save(profileId: 'a', name: '  '),
        throwsFormatException,
      );
      for (final url in [
        '',
        'https://',
        'https://bad host',
        'file:///config',
        'https://example.invalid:88888',
      ]) {
        await expectLater(
          library.save(profileId: 'a', name: 'changed', url: url),
          throwsA(isA<Exception>()),
        );
      }
      await expectLater(
        library.save(profileId: 'a', name: 'changed', rawYaml: 'rules: ['),
        throwsFormatException,
      );
      expect(storage.profileSnapshot, before);
      expect(applied, isEmpty);
      expect(library.activeProfileOrNull!.name, 'a');
    },
  );

  test(
    'replacing a file applies only the active YAML and preserves the subscription URL',
    () async {
      await library.save(profileId: 'b', rawYaml: _direct);
      expect(applied, isEmpty);
      await library.save(profileId: 'a', name: 'renamed', rawYaml: _reject);
      library.load();
      expect(applied, ['a']);
      expect(library.activeProfileOrNull!.rawYaml, _reject);
      expect(library.activeProfileOrNull!.name, 'renamed');
      expect(library.activeProfileOrNull!.url, 'https://example.invalid/a');
      expect(library.profiles.last.rawYaml, _direct);
    },
  );

  test(
    'rejected replacement rolls back name, URL, YAML and selection together',
    () async {
      final original = storage.profileSnapshot;
      apply = (p) async {
        if (p!.name == 'reject') throw CoreException('bad replacement');
      };
      await expectLater(
        library.save(
          profileId: 'a',
          name: 'reject',
          url: 'https://example.invalid/changed',
          rawYaml: _reject,
        ),
        throwsA(isA<CoreException>()),
      );
      expect(storage.profileSnapshot, original);
      expect(applied, ['a']);
      expect(library.activeProfileOrNull!.name, 'a');
    },
  );

  test('a stale raw editor cannot overwrite a replacement', () async {
    final previous = library.activeProfileOrNull!.rawYaml;
    await library.save(profileId: 'a', rawYaml: _reject);
    await expectLater(
      library.save(
        profileId: 'a',
        rawYaml: previous,
        expectedRawYaml: previous,
      ),
      throwsA(isA<CoreException>()),
    );
    library.load();
    expect(library.activeProfileOrNull!.rawYaml, _reject);
    expect(applied, ['a']);
  });

  test(
    'an acknowledged external Web revision never reapplies a stale catalog',
    () async {
      final catalog = ProfileCatalog(
        revision: 'A',
        activeProfileId: 'a',
        profiles: [_subscription('a')],
      );
      final started = Completer<void>();
      final pending = Completer<String>();
      final web = ProfileLibrary(
        storage: storage,
        onChanged: () => notifications++,
        onToast: fail,
        applyActiveProfile: (_, _) async => fail('local apply'),
        commitRemote: (change, _) async {
          expect(change.revision, 'B');
          started.complete();
          return pending.future;
        },
      )..connect(catalog);
      expect(web.advanceRevision('A', 'B'), isTrue);
      expect(web.advanceRevision('A', 'late'), isFalse);
      expect(
        await web.acceptRemote(catalog, 'A', isCurrent: () => true),
        isFalse,
      );
      expect(web.activeProfileOrNull, same(catalog.profiles.single));
      final save = web.save(profileId: 'a', name: 'edit');
      await started.future;
      expect(web.advanceRevision('B', 'C'), isTrue);
      pending.complete('late');
      await expectLater(save, throwsA(isA<CoreException>()));
      expect(web.revision, 'C');
      expect(web.activeProfileOrNull?.name, 'a');
      expect(storage.writes, 0);
      expect(notifications, 0);
    },
  );

  test(
    'a hidden tab retires a catalog result already queued for installation',
    () async {
      final started = Completer<void>();
      final release = Completer<String>();
      final web =
          ProfileLibrary(
            storage: storage,
            onChanged: () => notifications++,
            onToast: errors.add,
            applyActiveProfile: (_, _) async => fail('local apply'),
            commitRemote: (_, _) {
              started.complete();
              return release.future;
            },
          )..connect(
            ProfileCatalog(
              revision: 'A',
              activeProfileId: 'a',
              profiles: [_subscription('a')],
            ),
          );
      final save = web.save(profileId: 'a', name: 'Pending');
      await started.future;
      var current = true;
      final read = web.acceptRemote(
        const ProfileCatalog(revision: 'B', activeProfileId: '', profiles: []),
        'A',
        isCurrent: () => current,
      );
      current = false;
      release.completeError(CoreException('write failed'));
      await expectLater(save, throwsA(isA<CoreException>()));
      expect(await read, isFalse);
      expect(web.activeProfileId, 'a');
      expect(web.revision, 'A');
      expect(notifications, 0);
    },
  );

  test('only a current hosted 401 invalidates the Web session', () async {
    final catalog = ProfileCatalog(
      revision: 'A',
      activeProfileId: 'a',
      profiles: [_subscription('a')],
    );
    var expired = 0;
    final web = ProfileLibrary(
      storage: storage,
      onChanged: () {},
      onToast: errors.add,
      onUnauthorized: () => expired++,
      applyActiveProfile: (_, _) async => fail('local apply'),
      fetch: (url) => fetch(url),
      commitRemote: (_, _) async => fail('invalid subscription commit'),
    )..connect(catalog);
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final lateUpdate = web.update('a');
    web.connect(catalog);
    pending.completeError(
      SubscriptionFetchException('expired', statusCode: 401),
    );
    expect(await lateUpdate, isFalse);
    expect(expired, 0);
    expect(errors, isEmpty);
    fetch = (_) async => 'error: expired';
    expect(await web.update('a'), isFalse);
    expect(expired, 0);
    fetch = (_) async =>
        throw SubscriptionFetchException('expired', statusCode: 401);
    expect(await web.update('a'), isFalse);
    expect(expired, 1);
    expect(storage.writes, 0);
  });

  test(
    'a rejected web write leaves server selection and browser storage alone',
    () async {
      final before = _catalog([_subscription('stale')], active: 'stale');
      final browser = MemoryStore()..profileSnapshot = before;
      final web = ProfileLibrary(
        storage: browser,
        onChanged: () {},
        onToast: errors.add,
        applyActiveProfile: (_, _) async => fail('local apply'),
        commitRemote: (change, active) async {
          applied.add(active?.name);
          throw CoreException('rejected');
        },
      )..load();
      expect(web.profiles, isEmpty);
      web.connect(
        const ProfileCatalog(revision: '0', activeProfileId: '', profiles: []),
      );
      await expectLater(
        web.addLocal(name: 'bad', content: 'rules: ["MATCH,MissingProxy"]'),
        throwsA(isA<CoreException>()),
      );
      expect(web.profiles, isEmpty);
      web.connect(
        ProfileCatalog(
          revision: '1',
          activeProfileId: 'a',
          profiles: [_subscription('a'), _subscription('b')],
        ),
      );
      await web.select('b');
      expect(web.activeProfileId, 'a');
      expect(web.revision, '1');
      expect(applied, ['bad', 'b']);
      expect(browser.profileSnapshot, before);
    },
  );

  test('clearing a shared-core selection keeps the catalog entries', () async {
    ProfileChange? change;
    Profile? appliedActive;
    final web =
        ProfileLibrary(
          storage: storage,
          onChanged: () => notifications++,
          onToast: errors.add,
          applyActiveProfile: (_, _) async => fail('local apply'),
          commitRemote: (next, active) async {
            change = next;
            appliedActive = active;
            return '${int.parse(next.revision) + 1}';
          },
        )..connect(
          ProfileCatalog(
            revision: '1',
            activeProfileId: 'a',
            profiles: [_subscription('a'), _subscription('b')],
          ),
        );
    await web.clearActive();
    expect(change?.activeProfileId, isEmpty);
    expect(change?.apply, isTrue);
    expect(appliedActive, isNull);
    expect(web.activeProfileId, isEmpty);
    expect(web.activeProfileOrNull, isNull);
    expect(web.profiles.map((p) => p.id), ['a', 'b']);
    expect(web.revision, '2');
    expect(notifications, 1);
    expect(errors, isEmpty);
  });

  test('unchanged Web reapply does not clear runtime projections', () async {
    var remoteApplied = 0;
    final source = _subscription('a');
    final web =
        ProfileLibrary(
          storage: storage,
          onChanged: () {},
          onToast: errors.add,
          fetch: (_) async => source.rawYaml,
          applyActiveProfile: (_, _) async => fail('local apply'),
          onRemoteApplied: () => remoteApplied++,
          commitRemote: (change, active) async =>
              '${int.parse(change.revision) + 1}',
        )..connect(
          ProfileCatalog(
            revision: '1',
            activeProfileId: 'a',
            profiles: [source, _subscription('b')],
          ),
        );
    await web.select('a');
    await web.update('a');
    expect(remoteApplied, 0);
    await web.save(profileId: 'a', rawYaml: _reject);
    expect(remoteApplied, 1);
    await web.select('b');
    expect(remoteApplied, 2);
    expect(errors, isEmpty);
  });

  test(
    'shared core reapplies explicit updates, not metadata or inactive edits',
    () async {
      final source = _subscription('a');
      final web =
          ProfileLibrary(
            storage: storage,
            onChanged: () {},
            onToast: errors.add,
            fetch: (_) async => source.rawYaml,
            applyActiveProfile: (_, _) async => fail('local apply'),
            commitRemote: (change, active) async {
              if (change.apply) applied.add(active?.id);
              return '${int.parse(change.revision) + 1}';
            },
          )..connect(
            ProfileCatalog(
              revision: '1',
              activeProfileId: 'a',
              profiles: [source, _subscription('b')],
            ),
          );
      await web.save(profileId: 'a', name: 'changed');
      await web.save(profileId: 'b', rawYaml: source.rawYaml);
      await web.update('b');
      expect(applied, isEmpty);
      await web.update('a');
      await web.save(profileId: 'a', rawYaml: source.rawYaml);
      await web.select('a');
      expect(applied, ['a', 'a', 'a']);
      expect(errors, isEmpty);
    },
  );

  test(
    'a stale catalog or metadata form cannot overwrite a newer server edit',
    () async {
      final original = _subscription('a');
      final web =
          ProfileLibrary(
            storage: storage,
            onChanged: () {},
            onToast: errors.add,
            applyActiveProfile: (_, _) async => fail('local apply'),
            commitRemote: (change, active) async => '2',
          )..connect(
            ProfileCatalog(
              revision: '1',
              activeProfileId: '',
              profiles: [original],
            ),
          );
      expect(web.activeProfileOrNull, isNull);
      await web.save(profileId: 'a', name: 'updated');
      expect(
        await web.acceptRemote(
          const ProfileCatalog(
            revision: 'old',
            activeProfileId: '',
            profiles: [],
          ),
          '1',
          isCurrent: () => true,
        ),
        isFalse,
      );
      await expectLater(
        web.save(profileId: 'a', name: 'stale', expectedMetadata: original),
        throwsA(isA<CoreException>()),
      );
      expect(web.profiles.single.name, 'updated');
      expect(web.activeProfileOrNull, isNull);
    },
  );

  test(
    'a download from an expired session cannot replace a reconnected profile',
    () async {
      final pending = Completer<String>();
      final web = ProfileLibrary(
        storage: storage,
        onChanged: () {},
        onToast: errors.add,
        fetch: (_) => pending.future,
        applyActiveProfile: (_, _) async => fail('local apply'),
        commitRemote: (_, _) async => fail('stale write'),
      );
      final original = _subscription('a');
      final catalog = ProfileCatalog(
        revision: '1',
        activeProfileId: 'a',
        profiles: [original],
      );
      web.connect(catalog);
      final update = web.update('a');
      web.disconnect(clear: true);
      expect(web.profiles, isEmpty);
      web.connect(catalog);
      pending.complete(_reject);
      expect(await update, isFalse);
      expect(web.activeProfileOrNull, same(original));
      expect(web.updatingProfiles, isEmpty);
    },
  );

  test(
    'a disconnected Web catalog is read-only, including downloads and no-op saves',
    () async {
      final web =
          ProfileLibrary(
            storage: storage,
            onChanged: () {},
            onToast: errors.add,
            fetch: (_) async => fail('offline download'),
            applyActiveProfile: (_, _) async => fail('local apply'),
            commitRemote: (_, _) async => fail('offline write'),
          )..connect(
            ProfileCatalog(
              revision: '1',
              activeProfileId: 'a',
              profiles: [_subscription('a')],
            ),
          );
      web.disconnect(clear: false);
      expect(await web.update('a'), isFalse);
      await expectLater(
        web.addUrl(name: 'new', url: 'https://example.invalid/sub'),
        throwsA(isA<CoreException>()),
      );
      await expectLater(
        web.save(profileId: 'a', name: 'a'),
        throwsA(isA<CoreException>()),
      );
      expect(web.activeProfileOrNull?.name, 'a');
      expect(web.revision, isNull);
      expect(web.updatingProfiles, isEmpty);
    },
  );

  test('a stop during a batch releases all reserved subscriptions', () async {
    final operations = CoreOperationQueue();
    library = native(storage, operations: operations)..load();
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final batch = library.updateAll();
    expect(library.updatingProfiles, {'a', 'b'});
    operations.requestStop();
    pending.complete(_reject);
    await batch;
    expect(storage.writes, 0);
    expect(library.updatingProfiles, isEmpty);
    expect(await library.update('b'), isTrue);
    expect(storage.writes, 1);
  });

  test('an old subscription response cannot overwrite a new URL', () async {
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final update = library.update('a');
    await library.save(profileId: 'a', url: 'https://example.invalid/new');
    pending.complete(_direct);
    expect(await update, isFalse);
    library.load();
    expect(library.activeProfileOrNull!.url, 'https://example.invalid/new');
    expect(library.activeProfileOrNull!.rawYaml, contains('MATCH,DIRECT'));
    expect(applied, isEmpty);
    expect(errors.single, contains('订阅地址'));
  });

  test('an update keeps a rename made during the download', () async {
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final update = library.update('a');
    await library.save(profileId: 'a', name: 'renamed');
    pending.complete('rules: ["MATCH,REJECT"]');
    expect(await update, isTrue);
    library.load();
    expect(library.activeProfileOrNull!.name, 'renamed');
    expect(library.activeProfileOrNull!.rawYaml, contains('REJECT'));
    expect(library.updatingProfiles, isEmpty);
    expect(errors, isEmpty);
  });

  test('a pending refresh cannot overwrite an edit to the source', () async {
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final update = library.update('a');
    await library.save(profileId: 'a', rawYaml: _reject);
    pending.complete(_direct);
    expect(await update, isFalse);
    library.load();
    expect(library.activeProfileOrNull!.rawYaml, _reject);
    expect(errors.single, contains('下载期间原始配置已更改'));
  });

  for (final all in [false, true]) {
    test(
      '${all ? 'batch' : 'single'} refresh rolls back only the rejected profile',
      () async {
        apply = (profile) async {
          if (profile!.rawYaml.contains('REJECT')) {
            throw CoreException('not accepted');
          }
        };
        if (all) {
          await library.updateAll();
        } else {
          expect(await library.update('a'), isFalse);
        }
        expect(errors.single, contains('not accepted'));
        expect(applied, ['a']);
        expect(library.updatingProfiles, isEmpty);
        library.load();
        expect(library.activeProfileOrNull!.rawYaml, contains('DIRECT'));
        expect(
          library.profiles.last.rawYaml,
          contains(all ? 'REJECT' : 'DIRECT'),
        );
      },
    );
  }

  test(
    'a removed subscription cannot be revived by a pending download',
    () async {
      final pending = Completer<String>();
      fetch = (_) => pending.future;
      final update = library.update('b');
      await library.delete('b');
      pending.complete(_reject);
      expect(await update, isFalse);
      await library.delete('a');
      library.load();
      expect(library.profiles, isEmpty);
      expect(library.activeProfileId, isEmpty);
      expect(applied, [null]);
      expect(errors, isEmpty);
    },
  );
}
