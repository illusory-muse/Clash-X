import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void useLoopbackTransport(Dio dio) {}

WebSocketChannel openControllerSocket(Uri uri, String secret) =>
    WebSocketChannel.connect(uri);
