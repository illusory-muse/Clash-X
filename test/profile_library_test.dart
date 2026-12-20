import 'dart:async';

import 'package:clashx/models/models.dart';
import 'package:clashx/state/features/profile_library.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

Profile _subscription(String id) => Profile(
  id: id,
  name: id,
  url: 'https://example.invalid/$id',
  rawYaml: 'rules: ["MATCH,DIRECT"]',
  overrideYaml: 'ipv6: false',
  updatedAt: DateTime(2026),
);

void main() {
  late ProfileLibrary library;
  late MemoryStore storage;
  late List<String> errors;
  late List<String?> applied;
  late Future<String> Function(String url) fetch;
  late Future<void> Function(Profile? profile) apply;

  setUp(() {
    storage = MemoryStore();
    errors = [];
    applied = [];
    fetch = (_) async => 'rules: ["MATCH,REJECT"]';
    apply = (_) async {};
    library =
        ProfileLibrary(
            storage: storage,
            onChanged: () {},
            onToast: errors.add,
            fetch: (url) => fetch(url),
            applyActiveProfile: () async {
              final profile = library.activeProfileOrNull;
              applied.add(profile?.id);
              await apply(profile);
            },
          )
          ..profiles = [_subscription('a'), _subscription('b')]
          ..activeProfileId = 'a';
    storage.values['cx_profiles_v1'] = Profile.encodeList(library.profiles);
    storage.values['cx_active_profile_v1'] = library.activeProfileId;
  });

  test('a rejected selection rolls back before the next edit runs', () async {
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
    final edit = library.save(profileId: 'a', overrideYaml: 'ipv6: true');
    applying.completeError(CoreException('bad config'));
    await Future.wait([select, edit]);
    expect(applied, ['b', 'a', 'a']);
    expect(errors.single, contains('bad config'));
    library.load();
    expect(library.activeProfileId, 'a');
    expect(library.activeProfileOrNull!.overrideYaml, 'ipv6: true');
  });

  test(
    'failed storage write leaves both records intact and never reloads',
    () async {
      storage.rejectOnce = 'cx_active_profile_v1';
      await expectLater(
        library.addLocal(name: 'new', content: 'rules: []'),
        throwsStateError,
      );
      expect(applied, isEmpty);
      library.load();
      expect(library.profiles.map((p) => p.id), ['a', 'b']);
      expect(library.activeProfileId, 'a');
      await library.select('b');
      expect(applied, ['b']);
    },
  );

  test(
    'profile details persist without changing selection or reloading YAML',
    () async {
      final original = library.activeProfileOrNull!;
      final downloads = <String>[];
      fetch = (url) async {
        downloads.add(url);
        return 'rules: []';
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
      expect(saved.overrideYaml, original.overrideYaml);
      expect(library.profiles.last.name, '备用');
      expect(downloads, isEmpty);
      expect(applied, isEmpty);
      expect(await library.update('a'), isTrue);
      expect(downloads, [address]);
      expect(applied, ['a']);
    },
  );

  test(
    'invalid metadata and file replacements do not change the profile',
    () async {
      final before = Map.of(storage.values);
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
      expect(storage.values, before);
      expect(applied, isEmpty);
      expect(library.activeProfileOrNull!.name, 'a');
    },
  );

  test(
    'replacing a file applies only the active YAML and preserves overrides',
    () async {
      await library.save(profileId: 'b', rawYaml: 'mode: rule');
      expect(applied, isEmpty);
      await library.save(
        profileId: 'a',
        name: 'renamed',
        rawYaml: 'mode: direct',
      );
      library.load();
      expect(applied, ['a']);
      expect(library.activeProfileOrNull!.overrideYaml, 'ipv6: false');
      expect(library.activeProfileOrNull!.rawYaml, 'mode: direct');
      expect(library.activeProfileOrNull!.name, 'renamed');
      expect(library.activeProfileOrNull!.url, 'https://example.invalid/a');
      expect(library.profiles.last.rawYaml, 'mode: rule');
    },
  );

  test(
    'rejected replacement rolls back name, URL, YAML and selection together',
    () async {
      final original = Map.of(storage.values);
      apply = (p) async {
        if (p!.name == 'reject') throw CoreException('bad replacement');
      };
      await expectLater(
        library.save(
          profileId: 'a',
          name: 'reject',
          url: 'https://example.invalid/changed',
          rawYaml: 'mode: direct',
        ),
        throwsA(isA<CoreException>()),
      );
      expect(storage.values, original);
      expect(applied, ['a', 'a']);
      expect(library.activeProfileOrNull!.name, 'a');
    },
  );

  test('a stale raw editor cannot overwrite a replacement', () async {
    final previous = library.activeProfileOrNull!.rawYaml;
    await library.save(profileId: 'a', rawYaml: 'rules: []');
    await expectLater(
      library.save(
        profileId: 'a',
        rawYaml: previous,
        expectedRawYaml: previous,
      ),
      throwsA(isA<CoreException>()),
    );
    library.load();
    expect(library.activeProfileOrNull!.rawYaml, 'rules: []');
    expect(applied, ['a']);
  });

  test(
    'shared core never rolls back to an unverified browser profile',
    () async {
      late ProfileLibrary web;
      final browser = MemoryStore();
      web = ProfileLibrary(
        storage: browser,
        onChanged: () {},
        onToast: errors.add,
        sharedCore: true,
        applyActiveProfile: () async {
          applied.add(web.activeProfileOrNull?.name);
          throw CoreException('rejected');
        },
      );
      await expectLater(
        web.addLocal(name: 'bad', content: 'rules: ["MATCH,MissingProxy"]'),
        throwsA(isA<CoreException>()),
      );
      web.load();
      expect(web.profiles, isEmpty);
      expect(applied, ['bad']);
      web.profiles = [_subscription('a'), _subscription('b')];
      browser.values['cx_profiles_v1'] = Profile.encodeList(web.profiles);
      web.activeProfileId = 'a';
      await web.select('b');
      web.load();
      expect(web.activeProfileId, 'a');
      expect(applied, ['bad', 'b']);
    },
  );

  test(
    'shared core reapplies explicit updates, not metadata or inactive edits',
    () async {
      final source = _subscription('a');
      final web = ProfileLibrary(
        storage: storage,
        onChanged: () {},
        onToast: errors.add,
        fetch: (_) async => source.rawYaml,
        sharedCore: true,
        applyActiveProfile: () async => applied.add('apply'),
      )..load();
      await web.save(profileId: 'a', name: 'changed');
      await web.save(profileId: 'b', rawYaml: source.rawYaml);
      await web.update('b');
      expect(applied, isEmpty);
      await web.update('a');
      await web.save(profileId: 'a', rawYaml: source.rawYaml);
      await web.save(profileId: 'a', overrideYaml: source.overrideYaml);
      await web.select('a');
      expect(applied, hasLength(4));
      expect(errors, isEmpty);
    },
  );

  test('an old subscription response cannot overwrite a new URL', () async {
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final update = library.update('a');
    await library.save(profileId: 'a', url: 'https://example.invalid/new');
    pending.complete('mode: global');
    expect(await update, isFalse);
    library.load();
    expect(library.activeProfileOrNull!.url, 'https://example.invalid/new');
    expect(library.activeProfileOrNull!.rawYaml, contains('MATCH,DIRECT'));
    expect(applied, isEmpty);
    expect(errors.single, contains('订阅地址'));
  });

  test('an update keeps overrides edited during the download', () async {
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final update = library.update('a');
    await library.save(profileId: 'a', overrideYaml: 'ipv6: true');
    pending.complete('rules: ["MATCH,REJECT"]');
    expect(await update, isTrue);
    library.load();
    expect(library.activeProfileOrNull!.overrideYaml, 'ipv6: true');
    expect(library.activeProfileOrNull!.rawYaml, contains('REJECT'));
    expect(library.updatingProfiles, isEmpty);
    expect(errors, isEmpty);
  });

  test('a pending refresh cannot overwrite an edit to the source', () async {
    final pending = Completer<String>();
    fetch = (_) => pending.future;
    final update = library.update('a');
    await library.save(profileId: 'a', rawYaml: 'mode: direct');
    pending.complete('mode: global');
    expect(await update, isFalse);
    library.load();
    expect(library.activeProfileOrNull!.rawYaml, 'mode: direct');
    expect(errors.single, contains('下载期间已编辑'));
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
        expect(applied, ['a', 'a']);
        expect(library.updatingProfiles, isEmpty);
        library.load();
        expect(library.activeProfileOrNull!.rawYaml, contains('DIRECT'));
        expect(
          library.profiles.last.rawYaml,
          contains(all ? 'REJECT' : 'DIRECT'),
        );
        expect(library.profiles.last.overrideYaml, 'ipv6: false');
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
      pending.complete('rules: []');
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
