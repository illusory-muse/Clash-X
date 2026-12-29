import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/state/features/provider_refresh.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeApi extends MihomoApi {
  _FakeApi() : super(baseUrl: 'http://127.0.0.1:1', secret: '');

  int calls = 0;
  ProviderRefreshResult result = const ProviderRefreshResult();
  Object? error;
  Completer<ProviderRefreshResult>? gate;

  @override
  Future<ProviderRefreshResult> refreshProviders() async {
    calls++;
    if (gate case final gate?) return gate.future;
    if (error case final error?) throw error;
    return result;
  }
}

Profile _profile(
  String id, {
  String yaml = 'proxies: []\n',
  DateTime? updatedAt,
  String url = 'https://example.com/sub',
}) => Profile(
  id: id,
  name: id,
  url: url,
  rawYaml: yaml,
  updatedAt: updatedAt ?? DateTime(2026, 12, 29, 12),
);

void main() {
  group('ProviderRefreshCoordinator', () {
    late _FakeApi api;
    late List<Profile> profiles;
    late String activeId;
    late bool running;
    late List<String> toasts;
    late int refreshed;
    late ProviderRefreshCoordinator coordinator;

    setUp(() {
      api = _FakeApi();
      profiles = [_profile('a'), _profile('b')];
      activeId = 'a';
      running = true;
      toasts = [];
      refreshed = 0;
      coordinator = ProviderRefreshCoordinator(
        apiProvider: () => api,
        coreRunning: () => running,
        profiles: () => profiles,
        activeProfileId: () => activeId,
        onToast: toasts.add,
        onRefreshed: () async => refreshed++,
        abortRetryDelay: const Duration(milliseconds: 10),
      );
    });

    tearDown(() => coordinator.close());

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('active profile update refreshes immediately and reloads nodes',
        () async {
      api.result = const ProviderRefreshResult(
        updated: [ProviderRefreshEntry(kind: 'proxy', name: 'p')],
      );
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(api.calls, 1);
      expect(refreshed, 1);
      expect(toasts, isEmpty);
      expect(coordinator.hasPending, isFalse);
    });

    test('non-active update stays pending until it becomes active',
        () async {
      coordinator.markUpdated(profiles[1]);
      await settle();
      expect(api.calls, 0);
      expect(coordinator.hasPending, isTrue);

      activeId = 'b';
      coordinator.tryTrigger();
      await settle();
      expect(api.calls, 1);
      expect(coordinator.hasPending, isFalse);
    });

    test('core down keeps intent pending until core recovers', () async {
      running = false;
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(api.calls, 0);

      running = true;
      coordinator.tryTrigger();
      await settle();
      expect(api.calls, 1);
    });

    test('edited profile invalidates its pending intent', () async {
      coordinator.markUpdated(profiles[1]);
      profiles[1] = _profile(
        'b',
        yaml: 'proxies: [edited]\n',
        updatedAt: DateTime(2026, 12, 29, 13),
      );
      activeId = 'b';
      coordinator.tryTrigger();
      await settle();
      expect(api.calls, 0);
      expect(coordinator.hasPending, isFalse);
    });

    test('deleted profile intent is pruned', () async {
      coordinator.markUpdated(profiles[1]);
      profiles.removeAt(1);
      coordinator.tryTrigger();
      await settle();
      expect(api.calls, 0);
      expect(coordinator.hasPending, isFalse);
    });

    test('local profile never marks pending', () async {
      coordinator.markUpdated(_profile('a', url: ''));
      await settle();
      expect(api.calls, 0);
      expect(coordinator.hasPending, isFalse);
    });

    test('failures aggregate into one toast capped at three names',
        () async {
      api.result = ProviderRefreshResult(
        failed: [
          for (var i = 1; i <= 5; i++)
            ProviderRefreshFailure(
              kind: 'proxy',
              name: 'p$i',
              reason: 'download',
            ),
        ],
      );
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(toasts, [
        '订阅已更新，但 5 个 Provider 刷新失败：p1、p2、p3 等（已保留旧内容）',
      ]);
      expect(coordinator.hasPending, isFalse);
    });

    test('aborted keeps intent pending without a toast', () async {
      api.result = const ProviderRefreshResult(
        aborted: [ProviderRefreshEntry(kind: 'rule', name: 'r')],
      );
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(toasts, isEmpty);
      expect(coordinator.hasPending, isTrue);
      // The bounded abort retry fires while the profile stays active.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(api.calls, greaterThan(1));
    });

    test('503 keeps intent pending silently', () async {
      api.error = ApiException('内核已停止', statusCode: 503);
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(toasts, isEmpty);
      expect(coordinator.hasPending, isTrue);
    });

    test('other API errors toast without raw error text', () async {
      api.error = ApiException(
        'https://example.com/sub?token=secret',
        statusCode: 500,
      );
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(toasts, ['订阅已更新，但 Provider 刷新失败（已保留旧内容）']);
      expect(coordinator.hasPending, isFalse);
    });

    test('in-flight refresh coalesces further triggers', () async {
      api.gate = Completer<ProviderRefreshResult>();
      coordinator.markUpdated(profiles[0]);
      coordinator.tryTrigger();
      coordinator.markUpdated(profiles[0]);
      await settle();
      expect(api.calls, 1);
      api.gate!.complete(const ProviderRefreshResult());
      await settle();
    });

    test('batch marking triggers at most one refresh', () async {
      coordinator.markUpdated(profiles[0], trigger: false);
      coordinator.markUpdated(profiles[1], trigger: false);
      await settle();
      expect(api.calls, 0);
      coordinator.tryTrigger();
      await settle();
      expect(api.calls, 1);
      // The non-active intent remains for when it is selected.
      expect(coordinator.hasPending, isTrue);
    });
  });

  group('MihomoApi.refreshProviders', () {
    test('posts to the batch endpoint and parses the contract', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final api = MihomoApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        secret: '',
      );
      addTearDown(() async {
        api.close();
        await server.close(force: true);
      });
      server.listen((request) async {
        expect(request.method, 'POST');
        expect(request.uri.path, '/cx/v1/providers/refresh');
        await request.drain<void>();
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'updated': [
              {'kind': 'proxy', 'name': 'a'},
            ],
            'failed': [
              {'kind': 'rule', 'name': 'a', 'reason': 'write'},
            ],
            'aborted': [
              {'kind': 'proxy', 'name': 'c'},
            ],
          }),
        );
        await request.response.close();
      });

      final result = await api.refreshProviders();
      expect(result.updated.single.name, 'a');
      expect(result.failed.single.kind, 'rule');
      expect(result.failed.single.reason, 'write');
      expect(result.aborted.single.name, 'c');
    });

    test('malformed response throws a format error', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final api = MihomoApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        secret: '',
      );
      addTearDown(() async {
        api.close();
        await server.close(force: true);
      });
      server.listen((request) async {
        await request.drain<void>();
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'updated': null}));
        await request.response.close();
      });

      await expectLater(
        api.refreshProviders(),
        throwsA(isA<ApiException>()),
      );
    });
  });
}
