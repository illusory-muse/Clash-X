import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

void useLoopbackTransport(Dio dio) {
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => HttpClient()..findProxy = (_) => 'DIRECT',
  );
  dio.options.followRedirects = false;
}
