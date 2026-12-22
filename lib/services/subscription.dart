import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../domain/runtime_config.dart';
import 'dio_errors.dart';

class SubscriptionFetchException implements Exception {
  SubscriptionFetchException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class SubscriptionFetcher {
  static const maxUrlBytes = 8 << 10;
  static const _tooLarge = '订阅内容过大（最大 4 MB）';
  static const _timeout = '订阅拉取超时，请检查网络或链接';
  static const _invalidUrl = '请输入有效的 HTTP 或 HTTPS 订阅地址';
  static final RegExp _invalidCharacters = RegExp(r'[\s\x00-\x1f\x7f\\]');

  static final Dio _directDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 25),
      sendTimeout: const Duration(seconds: 10),
      headers: {
        'User-Agent': 'clash.meta (ClashX/1.0) mihomo',
        'Accept': '*/*',
      },
      followRedirects: true,
      maxRedirects: 5,
    ),
  );

  static final Dio _hostedDio = Dio(
    BaseOptions(
      baseUrl: '${Uri.base.origin}/api',
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 35),
      sendTimeout: const Duration(seconds: 10),
      headers: {'Accept': 'text/plain, application/json'},
    ),
  );

  static String validateUrl(String url) {
    final trimmed = url.trim();
    if (exceedsUtf8Limit(trimmed, maxUrlBytes) ||
        _invalidCharacters.hasMatch(trimmed)) {
      throw SubscriptionFetchException(_invalidUrl);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw SubscriptionFetchException(_invalidUrl);
    }
    return trimmed;
  }

  static Future<String> fetch(String url, {Dio? client}) async =>
      _fetch(validateUrl(url), client ?? _directDio, hosted: false);

  /// Browser pages ask the authenticated host to download the subscription,
  /// avoiding CORS restrictions and keeping the host's destination safeguards.
  static Future<String> fetchFromServer(String url, {Dio? client}) async =>
      _fetch(validateUrl(url), client ?? _hostedDio, hosted: true);

  static Future<String> _fetch(
    String url,
    Dio dio, {
    required bool hosted,
  }) async {
    final cancel = CancelToken();
    try {
      // Dio receiveTimeout bounds gaps between chunks, not total transfer time.
      final body = await _download(dio, url, hosted, cancel).timeout(
        Duration(seconds: hosted ? 35 : 30),
        onTimeout: () {
          cancel.cancel();
          throw SubscriptionFetchException(_timeout);
        },
      );
      return validateBody(body);
    } on SubscriptionFetchException {
      rethrow;
    } on DioException catch (error) {
      if (isDioTimeout(error)) throw SubscriptionFetchException(_timeout);
      final status = error.response?.statusCode;
      if (status != null) {
        throw _httpError(
          status,
          hosted,
          hosted ? dioResponseErrorMessage(error) : null,
        );
      }
      throw SubscriptionFetchException(_networkError(hosted));
    } on Exception {
      // Stream/socket failures may include a secret URL. Never surface it.
      throw SubscriptionFetchException(_networkError(hosted));
    }
  }

  static String _networkError(bool hosted) =>
      hosted ? '无法连接 Clash-X 服务，请检查后端是否运行' : '订阅拉取失败，请检查网络或订阅地址';

  static Future<String> _download(
    Dio dio,
    String url,
    bool hosted,
    CancelToken cancel,
  ) async {
    final res = await dio.request<ResponseBody>(
      hosted ? '/cx/subscription' : url,
      data: hosted ? {'url': url} : null,
      options: Options(
        method: hosted ? 'POST' : 'GET',
        contentType: hosted ? Headers.jsonContentType : null,
        responseType: ResponseType.stream,
        validateStatus: (_) => true,
      ),
      cancelToken: cancel,
    );
    final status = res.statusCode ?? 0;
    final ok = status >= 200 && status < 300 && status != 206;
    if (!ok && !hosted) {
      cancel.cancel();
      throw _httpError(status, false, null);
    }
    final limit = ok ? maxProfileBytes : 16 << 10;
    final length = int.tryParse(
      res.headers[Headers.contentLengthHeader]?.firstOrNull ?? '',
    );
    Never tooLarge() {
      // Cancelling just the downstream stream does not close Dio's adapter.
      cancel.cancel();
      if (!ok) throw _httpError(status, hosted, null);
      throw SubscriptionFetchException(_tooLarge);
    }

    if (length != null && length > limit) tooLarge();
    // Copy as we go: a very fragmented stream must not retain an unbounded
    // number of small backing buffers until the entire response arrives.
    final buffer = BytesBuilder();
    final response = res.data;
    if (response != null) {
      await for (final bytes in response.stream) {
        if (buffer.length + bytes.length > limit) tooLarge();
        buffer.add(bytes);
      }
    }
    if (!ok) {
      String? message;
      try {
        final data = jsonDecode(utf8.decode(buffer.takeBytes()));
        if (data is Map) {
          final value = data['message'] ?? data['error'];
          if (value is String && value.isNotEmpty) message = value;
        }
      } on FormatException {
        // Non-JSON error pages are not trusted user-facing messages.
      }
      throw _httpError(status, hosted, message);
    }
    try {
      return utf8.decode(buffer.takeBytes());
    } on FormatException {
      throw SubscriptionFetchException('订阅内容必须使用 UTF-8 编码');
    }
  }

  static SubscriptionFetchException _httpError(
    int status,
    bool hosted,
    String? message,
  ) {
    if (hosted && status == 401) message ??= '登录已过期，请重新打开启动日志中的登录链接';
    if (hosted && status == 403) message ??= '已拒绝跨站请求';
    return SubscriptionFetchException(
      message ?? '订阅拉取失败：服务器返回 HTTP $status',
      statusCode: status,
    );
  }

  static String validateBody(String body) {
    if (exceedsUtf8Limit(body, maxProfileBytes)) {
      throw SubscriptionFetchException(_tooLarge);
    }
    body = body.trim();
    if (body.isEmpty) throw SubscriptionFetchException('订阅返回了空内容');
    if (!body.contains(':')) {
      try {
        final cleaned = body.replaceAll(RegExp(r'\s+'), '');
        body = utf8.decode(base64.decode(cleaned)).trim();
      } on FormatException {
        throw SubscriptionFetchException('订阅内容不是有效的 Clash 配置');
      }
    }
    final error = validateProfileYaml(body, subscription: true);
    if (error != null) {
      throw SubscriptionFetchException('订阅内容不是有效的 Clash 配置：$error');
    }
    return body;
  }
}
