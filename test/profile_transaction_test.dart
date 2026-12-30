import 'dart:convert';
import 'dart:io';

import 'package:clashx/client/runtime_snapshot.dart';
import 'package:clashx/models/models.dart';
import 'package:clashx/services/key_value_store.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/services/platform_adapter.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/core/profile_transaction.dart';
import 'package:clashx/state/features/profile_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://localhost', secret: '');

  Future<void> Function()? beforeAcceptance;
  final writes = <String>[];
  int clears = 0;

  @override
  Future<void> clearConnections() async {
    clears++;
  }

  @override
  Future<RuntimeSnapshot> getSnapshot() async => RuntimeSnapshot(
    host: RuntimeHost.desktop,
    version: (sessionId: 'one', sequence: writes.length),
    mode: 'rule',
    mixedPort: 7890,
    tunEnabled: false,
    unifiedDelay: false,
    lanIps: const [],
  );

  @override
  Future<ControlState> sendCommand(Map<String, dynamic> command) async {
    expect(command['sessionId'], 'one');
    expect(command['expectedSequence'], writes.length);
    writes.add(command['payload'] as String);
    if (writes.length == 1) await beforeAcceptance?.call();
    return (
      version: (sessionId: 'one', sequence: writes.length),
      lastOperation: (
        id: command['id'] as String,
        outcome: CommandOutcome.applied,
      ),
    );
  }
}

class _Session extends LocalCoreSession {
  _Session(super.api);

  @override
  Future<CoreStatus> start(void Function() onExit) =>
      throw UnsupportedError('');

  @override
  Future<void> stop({required bool fast}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory home;
  late File target;
  late KeyValueStore storage;
  late ProfileLibrary library;
  late _Api api;
  late _Session session;

  Future<File> staged() async {
    final dir = await home.list().where((entry) => entry is Directory).single;
    return File('${dir.path}/profiles-v2.json');
  }

  Future<void> save() => library.addLocal(name: 'new', content: 'rules: []');

  setUp(() async {
    home = await Directory.systemTemp.createTemp('cx-publication-');
    PlatformAdapter.dataDirOverride = home.path;
    api = _Api();
    session = _Session(api);
    addTearDown(() async {
      PlatformAdapter.dataDirOverride = null;
      await session.close();
      await home.delete(recursive: true);
    });
    target = File('${home.path}/profiles-v2.json');
    SharedPreferences.setMockInitialValues({});
    storage = KeyValueStore();
    await storage.load();
    library = ProfileLibrary(
      storage: storage,
      applyActiveProfile: (active, commit) => ProfileTransaction(
        candidate: () => 'new',
        previous: () => 'old',
        commit: commit,
      ).run(session, active),
      onChanged: () {},
      onToast: fail,
    )..load();
  });

  test('staging failures and stale catalogs never reach the engine', () async {
    final transaction = ProfileTransaction(
      candidate: () => 'new',
      previous: () => 'old',
      commit: ([publish]) async => throw const FileSystemException('disk full'),
    );
    await expectLater(
      transaction.run(session, null),
      throwsA(isA<FileSystemException>()),
    );
    await target.writeAsString('external');
    await expectLater(save(), throwsStateError);
    expect(api.writes, isEmpty);
    expect(await target.readAsString(), 'external');
  });

  test(
    'a dropped publication cannot complete or rename after cleanup',
    () async {
      late StagedProfile stale;
      await expectLater(
        storage.replaceProfiles('pending', (stage) async {
          stale = stage;
        }),
        throwsStateError,
      );
      await expectLater(stale.publish(), throwsStateError);
      expect(storage.profileSnapshot, isNull);
      expect(await home.list().isEmpty, isTrue);
    },
  );

  test('the writer lock spans staging, apply and publication', () async {
    final other = KeyValueStore();
    await other.load();
    api.beforeAcceptance = () async {
      final candidate = await staged();
      final data = jsonDecode(await candidate.readAsString());
      expect(data['profiles'].single['name'], 'new');
      if (!Platform.isWindows) expect((await candidate.stat()).mode & 0x3f, 0);
      expect(await target.exists(), isFalse);
      expect(library.activeProfileOrNull, isNull);
      await expectLater(other.replaceProfiles('other'), throwsStateError);
    };
    await save();
    expect(api.writes, ['new']);
    expect(api.clears, 1);
    expect(library.activeProfileOrNull?.name, 'new');
    expect(await target.readAsString(), storage.profileSnapshot);
    expect(await home.list().length, 1);
  });

  test('rename failure compensates only a proven old selection', () async {
    api.beforeAcceptance = () async => (await staged()).delete();
    await expectLater(save(), throwsA(isA<FileSystemException>()));
    expect(api.writes, ['new', 'old']);
    expect(api.clears, 0);
    expect(library.activeProfileOrNull, isNull);
    expect(await home.list().isEmpty, isTrue);
  });

  test(
    'consumed candidate and matching disk confirm a lost rename reply',
    () async {
      api.beforeAcceptance = () async => (await staged()).rename(target.path);
      await save();
      expect(api.writes, ['new']);
      expect(api.clears, 1);
      expect(library.activeProfileOrNull?.name, 'new');
      expect(await target.readAsString(), storage.profileSnapshot);
    },
  );

  for (final third in [
    utf8.encode('external'),
    [0xff],
  ]) {
    test(
      'unconfirmed disk bytes $third block compensation and stale reload',
      () async {
        api.beforeAcceptance = () async {
          await (await staged()).delete();
          await target.writeAsBytes(third);
        };
        await expectLater(save(), throwsA(isA<ProfilePublicationUncertain>()));
        expect(library.loadError, isNotNull);
        await expectLater(save(), throwsA(isA<CoreException>()));
        expect(library.load, throwsA(isA<CoreException>()));
        expect(api.writes, ['new']);
        expect(api.clears, 0);
        expect(await target.readAsBytes(), third);
      },
    );
  }
}
