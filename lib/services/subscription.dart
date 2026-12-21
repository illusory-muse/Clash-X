import 'dart:convert';

import 'package:dio/dio.dart';

import '../domain/runtime_config.dart';
import 'dio_errors.dart';

class SubscriptionFetchException implements Exception {
  SubscriptionFetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SubscriptionFetcher {
  static final Dio _directDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 25),
      sendTimeout: const Duration(seconds: 10),
      responseType: ResponseType.plain,
      headers: {
        'User-Agent': 'clash.meta (ClashX/1.0) mihomo',
        'Accept': '*/*',
      },
      validateStatus: (status) => status != null && status < 400,
      followRedirects: true,
      maxRedirects: 5,
    ),
  );

  static Dio? _hostedDio;

  static Dio _hostedClient() => _hostedDio ??= Dio(
    BaseOptions(
      baseUrl: '${Uri.base.origin}/api',
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 35),
      sendTimeout: const Duration(seconds: 10),
      responseType: ResponseType.plain,
      headers: {'Accept': 'text/plain, application/json'},
      validateStatus: (status) => status != null && status < 400,
    ),
  );

  static final RegExp _whitespace = RegExp(r'\s');

  static String validateUrl(String url) {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        _whitespace.hasMatch(trimmed)) {
      throw SubscriptionFetchException('请输入有效的 HTTP 或 HTTPS 订阅地址');
    }
    return trimmed;
  }

  static Future<String> fetch(String url) async {
    final trimmed = validateUrl(url);
    String body;
    try {
      final res = await _directDio.get<String>(trimmed);
      body = res.data ?? '';
    } on DioException catch (e) {
      if (e.response != null && e.response!.statusCode != null) {
        throw SubscriptionFetchException(
          '订阅拉取失败：服务器返回 HTTP ${e.response!.statusCode}',
        );
      }
      if (isDioTimeout(e)) {
        throw SubscriptionFetchException('订阅拉取超时，请检查网络或链接');
      }
      throw SubscriptionFetchException('订阅拉取失败，请检查网络或订阅地址');
    }
    return _validateBody(body);
  }

  /// Browser pages ask the authenticated Clash-X host to download the
  /// subscription, avoiding CORS restrictions on subscription providers.
  static Future<String> fetchFromServer(String url, {Dio? client}) async {
    final trimmed = validateUrl(url);
    final dio = client ?? _hostedClient();
    String body;
    try {
      final res = await dio.post<String>(
        '/cx/subscription',
        data: {'url': trimmed},
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
        ),
      );
      body = res.data ?? '';
    } on DioException catch (e) {
      throw SubscriptionFetchException(_hostedError(e));
    }
    return _validateBody(body);
  }

  static String _hostedError(DioException error) {
    final message = dioResponseErrorMessage(error);
    if (message != null) return message;
    if (isDioTimeout(error)) return '订阅拉取超时，请检查网络或链接';
    final status = error.response?.statusCode;
    if (status == 401) return '登录已过期，请重新打开启动日志中的登录链接';
    if (status == 403) return '已拒绝跨站请求';
    if (status != null) return '订阅拉取失败：服务器返回 HTTP $status';
    return '无法连接 Clash-X 服务，请检查后端是否运行';
  }

  static String _validateBody(String body) {
    body = body.trim();
    if (body.isEmpty) {
      throw SubscriptionFetchException('订阅返回了空内容');
    }
    if (!body.contains(':')) {
      final decoded = _tryBase64(body);
      if (decoded != null) body = decoded;
    }
    final error = validateProfileYaml(body);
    if (error != null) {
      throw SubscriptionFetchException('订阅内容不是有效的 Clash 配置：$error');
    }
    return body;
  }

  static String? _tryBase64(String value) {
    try {
      final cleaned = value.replaceAll(RegExp(r'\s+'), '');
      var normalized = base64.normalize(cleaned);
      final decoded = utf8.decode(base64.decode(normalized));
      return decoded;
    } catch (_) {
      return null;
    }
  }
}
