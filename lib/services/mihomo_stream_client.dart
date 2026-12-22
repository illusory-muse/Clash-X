import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'loopback_http.dart' if (dart.library.io) 'loopback_http_io.dart';

class MihomoStreamClient {
  _LiveChannel? _traffic;
  _LiveChannel? _logs;
  _LiveChannel? _network;

  void start({
    required String secret,
    required Uri trafficUri,
    required Uri logsUri,
    required Uri networkUri,
    required void Function(Map<String, dynamic> event) onTraffic,
    required void Function(Map<String, dynamic> event) onLog,
    required void Function(Map<String, dynamic> event) onNetwork,
  }) {
    stop();
    _traffic = _LiveChannel(trafficUri, secret, onTraffic)..connect();
    _logs = _LiveChannel(logsUri, secret, onLog)..connect();
    _network = _LiveChannel(networkUri, secret, onNetwork)..connect();
  }

  void stop() {
    _traffic?.close();
    _logs?.close();
    _network?.close();
    _traffic = null;
    _logs = null;
    _network = null;
  }
}

/// A reconnect belongs to this subscription, never to its replacement.
class _LiveChannel {
  _LiveChannel(this.uri, this.secret, this.onEvent);

  final Uri uri;
  final String secret;
  final void Function(Map<String, dynamic> event) onEvent;
  WebSocketChannel? _socket;
  StreamSubscription<dynamic>? _subscription;
  Timer? _retry;
  bool _closed = false;
  int _failures = 0;

  void connect() {
    if (_closed) return;
    _retry = null;
    try {
      final socket = openControllerSocket(uri, secret);
      _socket = socket;
      socket.ready.then((_) {
        if (identical(_socket, socket)) _failures = 0;
      }, onError: (Object _) => _reconnect(socket));
      _subscription = socket.stream.listen(
        (frame) {
          if (identical(_socket, socket)) _decode(frame);
        },
        onDone: () => _reconnect(socket),
        onError: (Object _) => _reconnect(socket),
        cancelOnError: true,
      );
    } on Exception {
      _reconnect(_socket);
    }
  }

  void _decode(dynamic frame) {
    if (frame is! String) return;
    final Object? data;
    try {
      data = jsonDecode(frame);
    } on FormatException {
      return;
    }
    if (data is Map<String, dynamic>) onEvent(data);
  }

  void _reconnect(WebSocketChannel? source) {
    if (_closed || !identical(_socket, source) || _retry != null) return;
    _disconnect();
    _retry = Timer(Duration(milliseconds: 1500 << _failures), connect);
    if (_failures < 4) _failures++;
  }

  void _disconnect() {
    final socket = _socket;
    _socket = null;
    _subscription?.cancel().ignore();
    _subscription = null;
    socket?.sink.close().ignore();
  }

  void close() {
    _closed = true;
    _retry?.cancel();
    _disconnect();
  }
}
