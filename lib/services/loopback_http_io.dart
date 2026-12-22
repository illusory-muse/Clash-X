import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:web_socket_channel/io.dart';

HttpClient _directClient() => HttpClient()..findProxy = (_) => 'DIRECT';

IOWebSocketChannel openControllerSocket(Uri uri, String secret) {
  if (secret.isNotEmpty &&
      (uri.host != '127.0.0.1' || uri.userInfo.isNotEmpty)) {
    throw ArgumentError('控制接口必须使用本地回环地址');
  }
  final client = _directClient()
    ..connectionTimeout = const Duration(seconds: 4);
  return IOWebSocketChannel(
    WebSocket.connect(
          uri.toString(),
          customClient: client,
          headers: {
            if (secret.isNotEmpty)
              HttpHeaders.authorizationHeader: 'Bearer $secret',
          },
        )
        .timeout(const Duration(seconds: 8))
        .whenComplete(() => client.close(force: true)),
  );
}

void useLoopbackTransport(Dio dio) {
  dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: _directClient);
  dio.options.followRedirects = false;
}
