import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clashx/domain/runtime_config.dart';
import 'package:clashx/services/subscription.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({this.body = '', this.status = 200});

  String body;
  int status;
  DioException? failure;
  RequestOptions? lastOptions;
  String? lastBody;
  ResponseBody? streamed;
  final cancelled = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastOptions = options;
    if (requestStream != null) {
      final bytes = <int>[];
      await for (final chunk in requestStream) {
        bytes.addAll(chunk);
      }
      lastBody = utf8.decode(bytes);
    }
    if (failure != null) throw failure!;
    cancelFuture?.then((_) => cancelled.complete());
    if (streamed != null) return streamed!;
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: [
          status >= 400 ? Headers.jsonContentType : 'text/plain; charset=utf-8',
        ],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _client(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: 'https://clashx.example/api'));
  dio.httpClientAdapter = adapter;
  addTearDown(dio.close);
  return dio;
}

void main() {
  const address = 'https://example.invalid/sub?token=sensitive';
  const valid = 'rules: ["MATCH,DIRECT"]';
  final rejected = throwsA(isA<SubscriptionFetchException>());

  for (final hosted in [true, false]) {
    final download = hosted
        ? SubscriptionFetcher.fetchFromServer
        : SubscriptionFetcher.fetch;
    final label = hosted ? 'hosted' : 'native';
    test(
      '$label rejects HTTP 200 error documents, even encoded as base64',
      () async {
        for (final raw in [
          '{"code":403,"message":"expired"}',
          'error: link expired',
          'status: failed\n$valid',
          'Error: token expired\n$valid',
          'account: {active: false}',
          'mode: direct',
          'rules: []',
          'proxies: []\nproxy-providers: {}',
          'proxies: ["unavailable"]',
          'proxies: [{name: error}]',
          'proxy-groups: [{name: plan}]',
          'proxy-providers: {provider: {type: http}}',
          'proxy-providers: {provider: {type: file, path: ../outside}}',
          'rules: [expired]',
          'rules: ["MATCH,"]',
          'rules: ["DOMAIN,example.invalid"]',
          'rules: ["MATCH,DIRECT"]\nproxies: unavailable',
          '$valid\n---\nerror: expired',
          base64.encode(utf8.encode('{"message":"expired"}')),
        ]) {
          await expectLater(
            download(address, client: _client(_FakeAdapter(body: raw))),
            rejected,
            reason: raw,
          );
        }
      },
    );

    test(
      '$label accepts provider-only, group-only, inline, and rule-only subscriptions',
      () async {
        for (final raw in [
          'proxy-providers: {a: {type: http, url: https://example.invalid/nodes}}',
          'proxy-providers: {a: {type: file, path: ./providers/list.yaml}}',
          'proxy-providers: {a: {type: inline, payload: [{name: Test, type: direct}]}}',
          'rule-providers: {a: {type: inline, behavior: domain, payload: [example.invalid]}}',
          'proxies: [{name: HK, type: direct}]',
          'proxy-groups: [{name: G, type: select, proxies: [DIRECT]}]',
          '<<: {rules: ["MATCH,DIRECT"]}',
          'rules: ["match,DIRECT"]',
          'rules: ["AND,((DOMAIN,example.invalid),(NETWORK,TCP)),DIRECT"]',
          'rules: ["IP-CIDR,10.0.0.0/8,DIRECT,no-resolve"]',
          valid,
        ]) {
          final adapter = _FakeAdapter(body: raw);
          expect(await download(address, client: _client(adapter)), raw);
          expect(adapter.lastOptions!.responseType, ResponseType.stream);
          if (!hosted) {
            expect(adapter.lastOptions!.method, 'GET');
            expect(adapter.lastOptions!.uri.toString(), address);
          }
        }
      },
    );

    test(
      '$label rejects oversized bodies by header or decoded bytes and cancels',
      () async {
        for (final length in [maxProfileBytes + 1, 1, null]) {
          final body = StreamController<Uint8List>();
          final adapter = _FakeAdapter()
            ..streamed = ResponseBody(
              body.stream,
              200,
              headers: {
                if (length != null) Headers.contentLengthHeader: ['$length'],
              },
            );
          if (length == null || length == 1) {
            body.add(Uint8List(maxProfileBytes));
            body.add(Uint8List(1));
          }
          await expectLater(
            download(address, client: _client(adapter)),
            throwsA(
              isA<SubscriptionFetchException>().having(
                (e) => e.message,
                'message',
                contains('4 MB'),
              ),
            ),
          );
          await adapter.cancelled.future;
          await body.close();
        }
      },
    );

    test(
      '$label accepts exact byte limit but rejects malformed UTF-8 and partial responses',
      () async {
        final bytes = Uint8List(maxProfileBytes)
          ..fillRange(0, maxProfileBytes, 32);
        bytes.setAll(0, utf8.encode(valid));
        final adapter = _FakeAdapter()
          ..streamed = ResponseBody.fromBytes(bytes, 200);
        expect(await download(address, client: _client(adapter)), valid);
        final malformed = _FakeAdapter()
          ..streamed = ResponseBody.fromBytes([
            ...utf8.encode('$valid #'),
            0xff,
          ], 200);
        await expectLater(
          download(address, client: _client(malformed)),
          rejected,
        );
        for (final status in [206, 301, 403]) {
          final failed = _FakeAdapter(body: valid, status: status);
          await expectLater(
            download(address, client: _client(failed)),
            throwsA(
              isA<SubscriptionFetchException>().having(
                (error) => error.statusCode,
                'statusCode',
                status,
              ),
            ),
          );
        }
      },
    );
  }

  test(
    'URL validation limits UTF-8 bytes and blocks controls before issuing requests',
    () async {
      for (final url in [
        'https://example.invalid/${'注' * 2800}',
        'https://example.invalid/${'x' * SubscriptionFetcher.maxUrlBytes}',
        'https://example.invalid/test\x00token',
        'https://example.invalid:65536',
        'https://example.invalid:0',
        r'https://example.invalid\path',
        'not-a-url',
      ]) {
        final adapter = _FakeAdapter(body: valid);
        await expectLater(
          SubscriptionFetcher.fetch(url, client: _client(adapter)),
          rejected,
        );
        expect(adapter.lastOptions, isNull);
      }
      expect(
        () =>
            SubscriptionFetcher.validateBody('注' * (maxProfileBytes ~/ 3 + 1)),
        rejected,
      );
    },
  );

  testWidgets('an unfinished subscription has a total transfer timeout', (
    tester,
  ) async {
    final body = StreamController<Uint8List>();
    final adapter = _FakeAdapter()..streamed = ResponseBody(body.stream, 200);
    Object? result;
    unawaited(
      SubscriptionFetcher.fetch(address, client: _client(adapter)).then<void>(
        (value) => result = value,
        onError: (Object error) => result = error,
      ),
    );
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(body.hasListener, isTrue);
    body.add(utf8.encode(valid));
    await tester.pump(const Duration(seconds: 31));
    expect(
      result,
      isA<SubscriptionFetchException>().having(
        (e) => e.message,
        'message',
        contains('超时'),
      ),
    );
    expect(adapter.cancelled.isCompleted, isTrue);
    unawaited(body.close());
  });

  test(
    'Web subscription fetch posts the URL to the same-origin host',
    () async {
      final adapter = _FakeAdapter(body: '  rules: ["MATCH,DIRECT"]\n');
      final result = await SubscriptionFetcher.fetchFromServer(
        ' https://sub.example/path?token=a%2Bb ',
        client: _client(adapter),
      );
      expect(result, 'rules: ["MATCH,DIRECT"]');
      expect(adapter.lastOptions!.method, 'POST');
      expect(
        adapter.lastOptions!.uri.toString(),
        'https://clashx.example/api/cx/subscription',
      );
      expect(
        adapter.lastOptions!.headers[Headers.contentTypeHeader],
        Headers.jsonContentType,
      );
      expect(jsonDecode(adapter.lastBody!), {
        'url': 'https://sub.example/path?token=a%2Bb',
      });
    },
  );

  test(
    'Web subscription fetch keeps base64 subscription normalization',
    () async {
      final raw = 'proxies:\n  - {name: HK, type: direct}\nrules: []';
      final adapter = _FakeAdapter(body: base64.encode(utf8.encode(raw)));
      final result = await SubscriptionFetcher.fetchFromServer(
        'https://sub.example/base64',
        client: _client(adapter),
      );
      expect(result, raw);
    },
  );

  test(
    'Web subscription fetch surfaces server and validation errors',
    () async {
      Future<String> failWith(
        _FakeAdapter adapter, {
        String url = 'https://sub.example/list',
      }) async {
        try {
          await SubscriptionFetcher.fetchFromServer(
            url,
            client: _client(adapter),
          );
        } on SubscriptionFetchException catch (error) {
          return error.message;
        }
        fail('expected SubscriptionFetchException');
      }

      expect(
        await failWith(
          _FakeAdapter(body: '', status: 413)
            ..body = jsonEncode({'message': '订阅内容过大（最大 4 MB）'}),
        ),
        '订阅内容过大（最大 4 MB）',
      );
      expect(
        await failWith(
          _FakeAdapter(status: 401, body: '')
            ..body = jsonEncode({'message': '未登录或登录已过期，请使用启动日志中的登录链接访问'}),
        ),
        '未登录或登录已过期，请使用启动日志中的登录链接访问',
      );
      expect(
        await failWith(_FakeAdapter(status: 500, body: 'gateway down')),
        '订阅拉取失败：服务器返回 HTTP 500',
      );
      final timeout = _FakeAdapter();
      timeout.failure = DioException(
        requestOptions: RequestOptions(path: '/cx/subscription'),
        type: DioExceptionType.receiveTimeout,
      );
      expect(await failWith(timeout), '订阅拉取超时，请检查网络或链接');
      expect(await failWith(_FakeAdapter(body: '   ')), '订阅返回了空内容');
      expect(
        await failWith(_FakeAdapter(body: 'not: [valid')),
        contains('订阅内容不是有效的 Clash 配置'),
      );
      final untouched = _FakeAdapter(body: 'rules: []');
      expect(
        await failWith(untouched, url: 'ftp://sub.example/list'),
        '请输入有效的 HTTP 或 HTTPS 订阅地址',
      );
      expect(untouched.lastOptions, isNull);
    },
  );
}
