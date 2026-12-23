import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/linux/system_proxy.dart';
import 'package:clashx/services/macos/system_proxy.dart';
import 'package:clashx/services/system_proxy.dart';
import 'package:clashx/services/windows/system_proxy.dart';
import 'package:clashx/state/core/desktop_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

class _Storage implements ProxyStorage {
  String? contents;
  bool refuse = false;
  Completer<void>? hold;

  @override
  Future<String?> load() async => contents;

  @override
  Future<void> save(String? contents) async {
    if (refuse) throw StateError('storage failure');
    await hold?.future;
    this.contents = contents;
  }
}

class _GSettings {
  final values = <String, String>{
    'mode': "'auto'",
    'autoconfig-url': "'https://pac.invalid/?secret=top-secret'",
    'http.use-authentication': 'true',
    'http.authentication-password': "'top-secret'",
    'http.host': "'previous.invalid'",
    'http.port': '8000',
    'https.host': "''",
    'https.port': '0',
    'socks.host': "'::1'",
    'socks.port': '1080',
  };
  final operations = <String>[];
  String? fail;
  String? ignored;
  bool failAfter = false;

  Future<String> run(List<String> args) async {
    const schema = 'org.gnome.system.proxy';
    expect(args[1], startsWith(schema));
    final key = '${args[1].substring(schema.length)}.${args[2]}'.substring(1);
    expect(values, contains(key));
    expect(key, isNot(contains('password')));
    expect(key, isNot(contains('autoconfig-url')));
    operations.add('${args.first} $key');
    if (args.first == 'get') return '${values[key]}\n';
    expect(args.first, 'set');
    if (key == fail && !failAfter) throw StateError('write failed');
    if (key != ignored) values[key] = args.last;
    if (values['http.host'] == "'127.0.0.1'") {
      expect(values['http.use-authentication'], 'false');
    }
    if (key == fail) throw StateError('write may have failed');
    return '';
  }
}

class _MacServices {
  final values = <String, ProxyValues>{
    for (final service in ['id-A', 'id-B'])
      service: {
        'HTTPProxy': '$service.invalid',
        'HTTPPort': service == 'id-A' ? 80 : 3128,
        'HTTPEnable': 0,
        'HTTPSProxy': null,
        'HTTPSPort': null,
        'HTTPSEnable': null,
        'SOCKSProxy': 'tunnel.invalid',
        'SOCKSPort': 1080,
        'SOCKSEnable': 1,
        'ProxyAutoConfigEnable': 1,
        'ProxyAutoDiscoveryEnable': service == 'id-A' ? 1 : null,
      },
  };
  bool refuse = false;
  int commits = 0;

  Future<ProxyServices> read(Set<String>? services) async => {
    for (final id in services ?? values.keys)
      if (values.containsKey(id)) id: {...values[id]!},
  };

  Future<void> commit(ProxyServices expected, ProxyServices next) async {
    if (refuse) throw StateError('authorization denied');
    commits++;
    for (final id in next.keys) {
      expect(expected[id], values[id]);
      values[id] = {...next[id]!};
    }
  }
}

Future<void> _set(ProxyOwnership owner, bool enabled, [int port = 7890]) =>
    owner.set(enable: enabled, host: '127.0.0.1', port: port);

Future<void> _expectConflict(ProxyOwnership owner, _Storage storage) async {
  final journal = storage.contents;
  expect(journal, isNotNull);
  await expectLater(
    _set(owner, false),
    throwsA(
      isA<CoreException>().having(
        (error) => error.message,
        'recovery instructions',
        allOf(contains('7890'), contains('系统网络设置'), isNot(contains('secret'))),
      ),
    ),
  );
  expect(storage.contents, journal);
}

void main() {
  test(
    'intent alone is not ownership; recovery and exit preserve intent',
    () async {
      final settings = AppSettings(
        proxyEnabled: true,
        systemProxyEnabled: true,
        tunEnabled: true,
        resumeSystemProxyEnabled: true,
        resumeTunEnabled: true,
      );
      final writes = <bool>[];
      final desktop = DesktopProxy(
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
      expect(desktop.mayBeActive, isFalse);
      await desktop.restoreOnExit(fast: true);
      await desktop.suspendForRecovery();
      expect(writes, isEmpty);
      await desktop.restoreAfterStart();
      await desktop.suspendForRecovery();
      await desktop.suspendForRecovery();
      expect(settings.proxyEnabled && settings.systemProxyEnabled, isTrue);
      expect(desktop.mayBeActive, isFalse);
      await desktop.restoreAfterStart();
      await desktop.disableForStop();
      await desktop.restoreOnExit(fast: false);
      expect(writes, [true, false, true, false]);
      expect(
        settings.proxyEnabled ||
            settings.systemProxyEnabled ||
            settings.tunEnabled,
        isFalse,
      );
      expect(
        settings.resumeTunEnabled && settings.resumeSystemProxyEnabled,
        isTrue,
      );
    },
  );

  test(
    'master toggle also rolls back partial enable and retains dirty retries',
    () async {
      final settings = AppSettings();
      final writes = <bool>[];
      final desktop = DesktopProxy(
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
              if (writes.length <= 2) throw StateError('partial failure');
            },
      );
      await expectLater(
        desktop.setMaster(true, running: true),
        throwsStateError,
      );
      expect(writes, [true, false]);
      expect(desktop.mayBeActive, isTrue);
      await desktop.restoreOnExit(fast: false);
      expect(writes, [true, false, false]);
      expect(desktop.mayBeActive, isFalse);
    },
  );

  group('GNOME', () {
    late _Storage storage;
    late _GSettings gnome;
    late ProxyOwnership owner;
    late Map<String, String> original;

    setUp(() {
      storage = _Storage();
      gnome = _GSettings();
      original = {...gnome.values};
      owner = ProxyOwnership(LinuxProxy(gnome.run), storage);
    });

    test('no journal means no commands on restore', () async {
      await _set(owner, false);
      expect(gnome.operations, isEmpty);
    });

    test(
      'a new HTTP auth setting does not release an active local proxy',
      () async {
        await _set(owner, true);
        gnome.values['http.use-authentication'] = 'true';
        final edited = {...gnome.values};
        gnome.operations.clear();
        await _expectConflict(owner, storage);
        expect(gnome.values, edited);
        expect(gnome.operations.where((op) => op.startsWith('set')), isEmpty);
        gnome.values['http.host'] = "'replacement.invalid'";
        await _set(owner, false);
        expect(gnome.values['http.host'], "'replacement.invalid'");
        expect(gnome.values['http.use-authentication'], 'true');
        expect(storage.contents, isNull);
      },
    );

    test(
      'manual endpoints, authentication and auto mode across process restart',
      () async {
        await _set(owner, true);
        expect(gnome.values['mode'], "'manual'");
        expect(gnome.values['http.use-authentication'], 'false');
        expect(storage.contents, isNotNull);
        expect(storage.contents, isNot(contains('top-secret')));
        gnome.operations.clear();
        await _set(owner, true);
        expect(
          gnome.operations.where((command) => command.startsWith('set')),
          isEmpty,
        );
        await _set(owner, true, 9876);
        expect(gnome.values['http.port'], '9876');
        final recovered = ProxyOwnership(LinuxProxy(gnome.run), storage);
        await _set(recovered, false, 5555);
        expect(gnome.values, original);
        expect(storage.contents, isNull);
      },
    );

    test(
      'stale enable cannot override a new proxy owner, restore only owned endpoints',
      () async {
        await _set(owner, true);
        gnome.values['https.host'] = "'replacement.invalid'";
        gnome.values['mode'] = "'none'";
        await expectLater(
          _set(owner, true, 7891),
          throwsA(isA<CoreException>()),
        );
        await _set(owner, false);
        expect(gnome.values, {
          ...original,
          'mode': "'none'",
          'https.host': "'replacement.invalid'",
          'https.port': '7890',
        });
      },
    );

    test(
      'save failure and sensitive or unreadable old values abort before writes',
      () async {
        storage.refuse = true;
        await expectLater(_set(owner, true), throwsStateError);
        storage.refuse = false;
        for (final value in [
          "'user:top-secret@proxy.invalid'",
          'bad response',
        ]) {
          gnome.values['http.host'] = value;
          await expectLater(_set(owner, true), throwsA(isA<CoreException>()));
        }
        expect(
          gnome.operations.where((command) => command.startsWith('set')),
          isEmpty,
        );
        expect(storage.contents, isNull);
      },
    );

    test(
      'interrupted initial takeover recovers even after partial endpoint commit',
      () async {
        gnome.fail = 'https.host';
        gnome.failAfter = true;
        await expectLater(_set(owner, true), throwsStateError);
        expect(gnome.values['https.host'], "'127.0.0.1'");
        expect(gnome.values['https.port'], '0');
        gnome.fail = null;
        await _set(ProxyOwnership(LinuxProxy(gnome.run), storage), false);
        expect(gnome.values, original);
        expect(storage.contents, isNull);
      },
    );

    test(
      'interrupted second port change restores original rather than old loopback',
      () async {
        await _set(owner, true);
        gnome.fail = 'https.port';
        await expectLater(_set(owner, true, 12345), throwsStateError);
        gnome.fail = null;
        await _set(owner, false);
        expect(gnome.values, original);
      },
    );

    test(
      'failed restore and silently ignored OS writes are verified and retryable',
      () async {
        await _set(owner, true);
        gnome.fail = 'http.port';
        await expectLater(_set(owner, false), throwsStateError);
        expect(storage.contents, isNotNull);
        gnome.fail = null;
        gnome.ignored = 'socks.port';
        await expectLater(_set(owner, false), throwsA(isA<CoreException>()));
        expect(storage.contents, isNotNull);
        gnome.ignored = null;
        await _set(owner, false);
        expect(gnome.values, original);
        expect(storage.contents, isNull);
      },
    );

    test(
      'never expose credentials when an authentication guard is ignored',
      () async {
        gnome.ignored = 'http.use-authentication';
        await expectLater(_set(owner, true), throwsA(isA<CoreException>()));
        expect(gnome.values, original);
        await _set(owner, false);
        expect(storage.contents, isNull);
      },
    );

    test(
      'an active process retains ownership if its journal disappears',
      () async {
        await _set(owner, true);
        storage.contents = null;
        await _set(owner, false);
        expect(gnome.values, original);
      },
    );

    test('corrupt recovery records never become executable commands', () async {
      storage.contents = '{';
      await expectLater(_set(owner, false), throwsA(isA<CoreException>()));
      expect(gnome.operations, isEmpty);
      expect(storage.contents, '{');
      storage.contents = null;
      await _set(owner, true);
      final json = jsonDecode(storage.contents!);
      json['original']['org.gnome.system.proxy']['mode'] = 'untrusted';
      storage.contents = jsonEncode(json);
      gnome.operations.clear();
      final recovery = ProxyOwnership(LinuxProxy(gnome.run), storage);
      await expectLater(_set(recovery, false), throwsA(isA<CoreException>()));
      expect(gnome.operations, isEmpty);
    });
  });

  group('macOS', () {
    test(
      'an authenticated host on the leased port needs manual confirmation',
      () async {
        final mac = _MacServices();
        final storage = _Storage();
        final owner = ProxyOwnership(
          MacProxy(query: mac.read, commit: mac.commit),
          storage,
        );
        await _set(owner, true);
        final edited = mac.values['id-B']!;
        edited['HTTPSProxy'] = MacProxyEndpoint.authenticated;
        await _expectConflict(owner, storage);
        expect(mac.commits, 1);
        edited['HTTPSEnable'] = 0;
        await _set(owner, false);
        expect(
          mac.values['id-B']!['HTTPSProxy'],
          MacProxyEndpoint.authenticated,
        );
        expect(mac.values['id-B']!['HTTPSEnable'], 0);
        expect(storage.contents, isNull);
      },
    );

    test(
      'service-specific missing fields, disabled endpoints, PAC and discovery survive',
      () async {
        final mac = _MacServices();
        final original = await mac.read(null);
        final storage = _Storage();
        final owner = ProxyOwnership(
          MacProxy(query: mac.read, commit: mac.commit),
          storage,
        );
        await _set(owner, true);
        expect(mac.values['id-A']!['ProxyAutoConfigEnable'], 0);
        expect(mac.values['id-A']!['ProxyAutoDiscoveryEnable'], 0);
        expect(mac.values['id-A']!['HTTPSEnable'], 1);
        await _set(owner, true, 8001);
        await _set(owner, false);
        expect(mac.values, original);
        expect(mac.commits, 3);
      },
    );

    test('leave changed endpoints, added and deleted services alone', () async {
      final mac = _MacServices();
      final original = await mac.read(null);
      final storage = _Storage();
      final owner = ProxyOwnership(
        MacProxy(query: mac.read, commit: mac.commit),
        storage,
      );
      await _set(owner, true);
      mac.values['id-B']!['SOCKSProxy'] = 'new.invalid';
      mac.values['id-C'] = mac.values.remove('id-A')!;
      await _set(owner, false);
      expect(mac.values.keys, unorderedEquals(['id-B', 'id-C']));
      expect(mac.values['id-C']!['HTTPPort'], 7890);
      expect(mac.values['id-B']!['SOCKSProxy'], 'new.invalid');
      expect(mac.values['id-B']!['SOCKSPort'], 7890);
      expect(mac.values['id-B']!['HTTPProxy'], original['id-B']!['HTTPProxy']);
      expect(mac.values['id-B']!['HTTPSProxy'], isNull);
    });

    test(
      'authentication added to a protocol leaves other restores intact',
      () async {
        final mac = _MacServices();
        final original = await mac.read(null);
        final storage = _Storage();
        final owner = ProxyOwnership(
          MacProxy(query: mac.read, commit: mac.commit),
          storage,
        );
        await _set(owner, true);
        mac.values['id-A']!['HTTPProxy'] = MacProxyEndpoint.authenticated;
        mac.values['id-A']!['HTTPPort'] = 8080;
        await _set(owner, false);
        expect(
          mac.values['id-A']!['HTTPProxy'],
          MacProxyEndpoint.authenticated,
        );
        expect(mac.values['id-A']!['HTTPPort'], 8080);
        expect(mac.values['id-A']!['HTTPSProxy'], isNull);
        expect(mac.values['id-A']!['SOCKSPort'], 1080);
        expect(mac.values['id-B'], original['id-B']);
        expect(storage.contents, isNull);
        await expectLater(_set(owner, true), throwsA(isA<CoreException>()));
        expect(storage.contents, isNull);
      },
    );

    test('denied authorization never causes a blind rollback prompt', () async {
      final mac = _MacServices()..refuse = true;
      final storage = _Storage();
      final owner = ProxyOwnership(
        MacProxy(query: mac.read, commit: mac.commit),
        storage,
      );
      await expectLater(_set(owner, true), throwsStateError);
      await _set(owner, false);
      expect(mac.commits, 0);
      expect(storage.contents, isNull);
    });
  });

  group('Windows', () {
    test(
      'preserve externally edited active loopbacks until the OS releases them',
      () async {
        for (final edit in <ProxyValues>[
          {'flags': 11},
          {'pac': 'https://proxy.invalid/secret.pac'},
          {'server': 'http=corp.invalid:8888;https=127.0.0.1:7890'},
          {'server': 'socks=localhost:7890'},
        ]) {
          ProxyValues values = {'flags': 1, 'server': null, 'pac': null};
          final storage = _Storage();
          final backend = WindowsProxy(
            query: () => values,
            update: (next) => values = next,
          );
          await _set(ProxyOwnership(backend, storage), true);
          values.addAll(edit);
          final edited = {...values};
          final restarted = ProxyOwnership(backend, storage);
          await _expectConflict(restarted, storage);
          expect(values, edited);
          values['flags'] = 9; // WPAD and direct only, manual address dormant.
          await _set(restarted, false);
          expect(values, {...edited, 'flags': 9});
          expect(storage.contents, isNull);
        }
      },
    );

    test('an interrupted port migration protects the old port too', () async {
      ProxyValues values = {'flags': 1, 'server': null, 'pac': null};
      final storage = _Storage();
      final backend = WindowsProxy(
        query: () => values,
        update: (next) {
          if (next['server'] == '127.0.0.1:9876') {
            throw StateError('interrupted');
          }
          values = next;
        },
      );
      final owner = ProxyOwnership(backend, storage);
      await _set(owner, true);
      await expectLater(_set(owner, true, 9876), throwsStateError);
      values['flags'] = 11;
      await _expectConflict(ProxyOwnership(backend, storage), storage);
      expect(values['server'], '127.0.0.1:7890');
      values['server'] = '127.0.0.1:7891';
      await _set(owner, false);
      expect(values['server'], '127.0.0.1:7891');
      expect(storage.contents, isNull);
    });

    test(
      'save flags, per-protocol server and PAC before first write; restore across relaunch',
      () async {
        final original = {
          'flags': 15,
          'server': 'http=corp.invalid:8888;https=tls.invalid:8889',
          'pac': 'https://pac.invalid/',
        };
        ProxyValues values = {...original};
        final storage = _Storage();
        final windows = WindowsProxy(
          query: () => values,
          update: (next) {
            expect(storage.contents, isNotNull);
            values = next;
          },
        );
        await _set(ProxyOwnership(windows, storage), true);
        expect(values, {'flags': 3, 'server': '127.0.0.1:7890', 'pac': null});
        await _set(ProxyOwnership(windows, storage), false);
        expect(values, original);
      },
    );

    test('never turn off an externally selected Windows server', () async {
      ProxyValues values = {'flags': 1, 'server': null, 'pac': null};
      final storage = _Storage();
      final owner = ProxyOwnership(
        WindowsProxy(query: () => values, update: (next) => values = next),
        storage,
      );
      await _set(owner, true);
      values['server'] = 'new.invalid:7890';
      await _set(owner, false);
      expect(values, {'flags': 3, 'server': 'new.invalid:7890', 'pac': null});
      expect(storage.contents, isNull);
    });

    test(
      'fast shutdown cannot overtake an asynchronous pre-write snapshot',
      () async {
        final original = {'flags': 1, 'server': null, 'pac': null};
        ProxyValues values = {...original};
        final storage = _Storage()..hold = Completer<void>();
        final owner = ProxyOwnership(
          WindowsProxy(query: () => values, update: (next) => values = next),
          storage,
        );
        final settings = AppSettings(
          proxyEnabled: true,
          systemProxyEnabled: true,
        );
        final proxy = DesktopProxy(
          () => settings,
          activePort: () => 7890,
          write: owner.set,
        );
        final start = proxy.restoreAfterStart();
        await Future<void>.delayed(Duration.zero);
        final exit = proxy.restoreOnExit(fast: true);
        storage.hold!.complete();
        await Future.wait([start, exit]);
        expect(values, original);
        expect(storage.contents, isNull);
        expect(proxy.mayBeActive, isFalse);
      },
    );
  });

  test(
    'private recovery file is replaceable and only created for a takeover',
    () async {
      final dir = await Directory.systemTemp.createTemp('cx-proxy-test-');
      addTearDown(() => dir.delete(recursive: true));
      final storage = FileProxyStorage(() async => dir.path);
      expect(await storage.load(), isNull);
      expect(await dir.list().toList(), isEmpty);
      await storage.save('a');
      await storage.save('b');
      expect(await storage.load(), 'b');
      final backup = await dir.list().single;
      if (!Platform.isWindows) expect((await backup.stat()).mode & 0x3f, 0);
      await storage.save(null);
      expect(await storage.load(), isNull);
    },
  );
}
