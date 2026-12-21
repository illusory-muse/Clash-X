import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

class MihomoStreamClient {
  _LiveChannel? _traffic;
  _LiveChannel? _logs;
  _LiveChannel? _network;

  void start({
    required Uri trafficUri,
    required Uri logsUri,
    required Uri networkUri,
    required void Function(Map<String, dynamic> event) onTraffic,
    required void Function(Map<String, dynamic> event) onLog,
    required void Function(Map<String, dynamic> event) onNetwork,
  }) {
    stop();
    _traffic = _LiveChannel(trafficUri, onTraffic)..connect();
    _logs = _LiveChannel(logsUri, onLog)..connect();
    _network = _LiveChannel(networkUri, onNetwork)..connect();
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
  _LiveChannel(this.uri, this.onEvent);

  final Uri uri;
  final void Function(Map<String, dynamic> event) onEvent;
  WebSocketChannel? _socket;
  StreamSubscription<dynamic>? _subscription;
  Timer? _retry;
  bool _closed = false;

  void connect() {
    if (_closed) return;
    try {
      final socket = WebSocketChannel.connect(uri);
      _socket = socket;
      // Handshake errors also arrive through the stream's onError.
      socket.ready.ignore();
      _subscription = socket.stream.listen(
        _decode,
        onDone: _reconnect,
        onError: (Object _) => _reconnect(),
        cancelOnError: true,
      );
    } on Exception {
      _reconnect();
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

  void _reconnect() {
    if (_closed) return;
    _retry?.cancel();
    _retry = Timer(const Duration(milliseconds: 1500), connect);
  }

  void close() {
    _closed = true;
    _retry?.cancel();
    _subscription?.cancel().ignore();
    _socket?.sink.close().ignore();
  }
}
