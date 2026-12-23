class ApiException implements Exception {
  ApiException(this.message, {this.statusCode}) : isTimeout = false;
  ApiException.timeout()
    : message = '请求超时',
      statusCode = null,
      isTimeout = true;
  final bool isTimeout;
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}
