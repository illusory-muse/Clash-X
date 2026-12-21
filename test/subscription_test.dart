import 'dart:convert';
import 'dart:typed_data';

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
  return dio;
}

void main() {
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
