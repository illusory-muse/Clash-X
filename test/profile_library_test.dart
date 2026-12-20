import 'dart:async';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/state/features/profile_library.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryStore implements KeyValueStore {
  final values = <String, String>{};
  String? rejectOnce;

  @override
  Future<void> load() async {}

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String value) async {
    if (key == rejectOnce) {
      rejectOnce = null;
      throw StateError('storage failed');
    }
    values[key] = value;
  }
}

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
  late _MemoryStore storage;
  late List<String> errors;
  late List<String?> applied;
  late Future<String> Function(String url) fetch;
  late Future<void> Function(Profile? profile) apply;

  setUp(() {
    storage = _MemoryStore();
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
