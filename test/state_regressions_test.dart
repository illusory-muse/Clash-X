import 'dart:io';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:clashx/state/core/core_session.dart';
import 'package:clashx/state/features/exit_ip_monitor.dart';
import 'package:clashx/state/features/settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_store.dart';

class _ExitApi extends MihomoApi {
  _ExitApi() : super(baseUrl: 'http://127.0.0.1:1', secret: '');

  int checks = 0;
  Object? error;
  ExitIpInfo? result;

  @override
  Future<ExitIpInfo> checkExitIp({bool direct = false}) async {
    checks++;
    if (error != null) throw error!;
    return result!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'both per-app lists survive all mode, other settings writes and restart',
    () async {
      final storage = MemoryStore();
      final c = AppController(target: CoreTarget.android, storage: storage);
      addTearDown(c.dispose);
      final apps = c.perApp;
      apps.setMode('whitelist');
      apps.toggle('one');
      apps.setMode('blacklist');
      expect(apps.selected, isEmpty);
      apps.toggle('two');
      apps.setMode('all');
      expect(apps.selected, isEmpty);
      expect(apps.dirty, isTrue);
      c.toggleTheme();
      await c.pendingSettings;
      final unchanged = SettingsStore(storage)..load();
      expect(unchanged.value.perApp.whitelist, isEmpty);
      expect(unchanged.value.perApp.blacklist, isEmpty);
      await apps.save();
      expect(apps.dirty, isFalse);
      final restored = SettingsStore(storage)..load();
      expect(restored.value.darkMode, isTrue);
      expect(restored.value.perApp.mode, 'all');
      expect(restored.value.perApp.selected, isEmpty);
      expect(restored.value.perApp.whitelist, {'one'});
      expect(restored.value.perApp.blacklist, {'two'});
      c.settings = restored.value;
      apps.setMode('whitelist');
      expect(apps.selected, {'one'});
      apps.setMode('blacklist');
      expect(apps.selected, {'two'});
      apps.toggle('one');
      apps.toggle('one');
      apps.setMode('all');
      expect(apps.dirty, isFalse);
    },
  );

  testWidgets('automatic exit IP retries stop when the session changes', (
    tester,
  ) async {
    final api = _ExitApi()
      ..error = ExitIpException('出口检测超时')
      ..result = ExitIpInfo(ip: '203.0.113.8', region: 'JP · Japan');
    addTearDown(api.close);
    final monitor = ExitIpMonitor(
      apiProvider: () => api,
      canProbe: () => true,
      probeDirect: () => false,
      onChanged: () {},
      onToast: fail,
    );
    addTearDown(monitor.dispose);
    final first = monitor.autoCheck();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(api.checks, 2);
    monitor.invalidate();
    api.error = null;
    await monitor.check();
    await tester.pump(const Duration(milliseconds: 800));
    await first;
    expect(api.checks, 3);
    expect(monitor.info?.ip, '203.0.113.8');
    expect(monitor.checking, isFalse);
  });

  test('exit IP is cleared on failure and session invalidation', () async {
    final api = _ExitApi()
      ..result = ExitIpInfo(ip: '203.0.113.8', region: 'JP · Japan');
    final monitor = ExitIpMonitor(
      apiProvider: () => api,
      canProbe: () => true,
      probeDirect: () => false,
      onChanged: () {},
      onToast: (_) {},
    );
    addTearDown(monitor.dispose);
    await monitor.check();
    expect(monitor.info?.ip, '203.0.113.8');
    api.error = ExitIpException('出口检测超时');
    await monitor.check(silent: true);
    expect(monitor.info, isNull);
    expect(monitor.error, '出口检测超时');
    api.error = null;
    await monitor.check();
    expect(monitor.info?.ip, '203.0.113.8');
    monitor.invalidate();
    expect(monitor.info, isNull);
    expect(monitor.error, isNull);
    expect(monitor.checking, isFalse);
    api.close();
  });

  test('only a direct exit check requests the Web proxy bypass', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final paths = <String>[];
    server.listen((request) async {
      paths.add(request.uri.toString());
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"ip":"192.0.2.1","region":"Test"}');
      await request.response.close();
    });
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() async {
      HttpOverrides.global = old;
      await server.close(force: true);
    });
    final api = MihomoApi(
      baseUrl: 'http://127.0.0.1:${server.port}/api',
      secret: '',
    );
    addTearDown(api.close);
    await api.checkExitIp(direct: true);
    await api.checkExitIp();
    expect(paths, ['/api/cx/exit-ip?direct=1', '/api/cx/exit-ip']);
  });

  test(
    'proxy selection sends a quoted Web revision only when supplied',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tags = <String?>[];
      final sub = server.listen((request) async {
        tags.add(request.headers.value(HttpHeaders.ifMatchHeader));
        await request.drain<void>();
        request.response.statusCode = tags.length == 1 ? 204 : 409;
        await request.response.close();
      });
      final old = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() async {
        HttpOverrides.global = old;
        await sub.cancel();
        await server.close(force: true);
      });
      final api = MihomoApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        secret: 'test',
      );
      addTearDown(api.close);
      await api.selectProxy('Group', 'A');
      await expectLater(
        api.selectProxy('Group', 'B', revision: 'r2'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
      );
      expect(tags, [null, '"r2"']);
    },
  );

  test(
    'provider endpoint failure is not silently treated as no providers',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var status = HttpStatus.notFound;
      var body = '{"message":"bad"}';
      final sub = server.listen((request) async {
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.json;
        request.response.write(body);
        await request.response.close();
      });
      final old = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() async {
        HttpOverrides.global = old;
        await sub.cancel();
        await server.close(force: true);
      });
      final api = MihomoApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        secret: 'test',
      );
      addTearDown(api.close);
      await expectLater(
        api.getProviderProxies(),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );
      status = HttpStatus.internalServerError;
      await expectLater(api.getProviderProxies(), throwsA(isA<ApiException>()));
      status = HttpStatus.ok;
      await expectLater(api.getProviderProxies(), throwsA(isA<ApiException>()));
      await expectLater(api.getProxies(), throwsA(isA<ApiException>()));
      body = '{"providers":{},"proxies":{}}';
      expect(await api.getProviderProxies(), isEmpty);
      expect(await api.getProxies(), isEmpty);
      body = '{"providers":{"p":{"name":"p"}}}';
      expect((await api.getProviderProxies()).keys, ['p']);
    },
  );
}
