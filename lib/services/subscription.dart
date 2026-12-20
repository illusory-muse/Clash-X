import 'dart:convert';

import 'package:dio/dio.dart';

import '../utils/format.dart';
import '../domain/runtime_config.dart';

class SubscriptionFetchException implements Exception {
  SubscriptionFetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SubscriptionFetcher {
  static final Dio _dio = Dio(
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

  static String validateUrl(String url) {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        RegExp(r'\s').hasMatch(trimmed)) {
      throw SubscriptionFetchException('请输入有效的 HTTP 或 HTTPS 订阅地址');
    }
    return trimmed;
  }

  static Future<String> fetch(String url) async {
    final trimmed = validateUrl(url);
    String body;
    try {
      final res = await _dio.get<String>(trimmed);
      body = res.data ?? '';
    } on DioException catch (e) {
      if (e.response != null && e.response!.statusCode != null) {
        throw SubscriptionFetchException(
          '订阅拉取失败：服务器返回 HTTP ${e.response!.statusCode}',
        );
      }
      if (e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionTimeout) {
        throw SubscriptionFetchException('订阅拉取超时，请检查网络或链接');
      }
      throw SubscriptionFetchException('订阅拉取失败（可能是网络不可达或浏览器跨域限制）');
    }
    body = body.trim();
    if (body.isEmpty) {
      throw SubscriptionFetchException('订阅返回了空内容');
    }
    if (!body.contains(':')) {
      final decoded = _tryBase64(body);
      if (decoded != null) body = decoded;
    }
    final error = validateYamlFragment(body);
    if (error != null) {
      throw SubscriptionFetchException('订阅内容不是有效的 Clash 配置：$error');
    }
    try {
      final map = Map<String, dynamic>.from(
        (await Future.value(tryParseYamlMap(body))) ?? {},
      );
      if (map.isEmpty) {
        throw SubscriptionFetchException('订阅内容为空配置');
      }
    } catch (e) {
      if (e is SubscriptionFetchException) rethrow;
      throw SubscriptionFetchException('订阅内容解析失败：$e');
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
