import 'dart:convert';

import 'package:dio/dio.dart';

bool isDioTimeout(DioException error) =>
    error.type == DioExceptionType.connectionTimeout ||
    error.type == DioExceptionType.receiveTimeout ||
    error.type == DioExceptionType.sendTimeout;

/// Extracts a server-provided `message`/`error` field from JSON or map bodies.
/// Plain-text responses are only used when [allowPlainText] is requested.
String? dioResponseErrorMessage(
  DioException error, {
  bool allowPlainText = false,
}) {
  final data = error.response?.data;
  if (data is String) {
    final trimmed = data.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        return _messageFromPayload(jsonDecode(trimmed));
      } catch (_) {}
    }
    if (allowPlainText && trimmed.isNotEmpty && data.length < 300) {
      return trimmed;
    }
    return null;
  }
  return _messageFromPayload(data);
}

String? _messageFromPayload(Object? payload) {
  if (payload is! Map) return null;
  final raw = payload['message'] ?? payload['error'];
  return raw is String && raw.isNotEmpty ? raw : null;
}
