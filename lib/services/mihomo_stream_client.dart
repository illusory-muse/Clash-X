import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Owns the live traffic/log WebSocket connections and their reconnect timers.
/// Message parsing and state updates stay in the feature that consumes events.
class MihomoStreamClient {
  static const Duration _reconnectDelay = Duration(milliseconds: 1500);

  WebSocketChannel? _trafficChannel;
  WebSocketChannel? _logsChannel;
  StreamSubscription? _trafficSub;
  StreamSubscription? _logsSub;
  Timer? _trafficReconnect;
  Timer? _logsReconnect;
  int _generation = 0;
  bool _active = false;

  Uri? _trafficUri;
  Uri? _logsUri;
  bool Function()? _isActive;
  void Function(dynamic event)? _onTraffic;
  void Function(dynamic event)? _onLog;

  void start({
    required Uri trafficUri,
    required Uri logsUri,
    required bool Function() isActive,
    required void Function(dynamic event) onTraffic,
    required void Function(dynamic event) onLog,
  }) {
    stop();
    _active = true;
    final generation = ++_generation;
    _trafficUri = trafficUri;
    _logsUri = logsUri;
    _isActive = isActive;
    _onTraffic = onTraffic;
    _onLog = onLog;
    _connectTraffic(generation);
    _connectLogs(generation);
  }

  void stop() {
    _active = false;
    _generation++;
    _trafficReconnect?.cancel();
    _logsReconnect?.cancel();
    _trafficReconnect = null;
    _logsReconnect = null;
    _trafficSub?.cancel();
    _logsSub?.cancel();
    _trafficSub = null;
    _logsSub = null;
    _trafficChannel?.sink.close();
    _logsChannel?.sink.close();
    _trafficChannel = null;
    _logsChannel = null;
  }

  bool _isCurrent(int generation) =>
      _active && generation == _generation && (_isActive?.call() ?? false);

  void _connectTraffic(int generation) {
    if (!_isCurrent(generation)) return;
    final uri = _trafficUri;
    if (uri == null) return;
    try {
      final channel = WebSocketChannel.connect(uri);
      _trafficChannel = channel;
      _trafficSub = channel.stream.listen(
        (event) {
          if (!_isCurrent(generation)) return;
          _onTraffic?.call(event);
        },
        onDone: () => _scheduleTrafficReconnect(generation),
        onError: (_) => _scheduleTrafficReconnect(generation),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleTrafficReconnect(generation);
    }
  }

  void _scheduleTrafficReconnect(int generation) {
    if (!_isCurrent(generation)) return;
    _trafficReconnect?.cancel();
    _trafficReconnect = Timer(_reconnectDelay, () {
      _connectTraffic(generation);
    });
  }

  void _connectLogs(int generation) {
    if (!_isCurrent(generation)) return;
    final uri = _logsUri;
    if (uri == null) return;
    try {
      final channel = WebSocketChannel.connect(uri);
      _logsChannel = channel;
      _logsSub = channel.stream.listen(
        (event) {
          if (!_isCurrent(generation)) return;
          _onLog?.call(event);
        },
        onDone: () => _scheduleLogsReconnect(generation),
        onError: (_) => _scheduleLogsReconnect(generation),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleLogsReconnect(generation);
    }
  }

  void _scheduleLogsReconnect(int generation) {
    if (!_isCurrent(generation)) return;
    _logsReconnect?.cancel();
    _logsReconnect = Timer(_reconnectDelay, () {
      _connectLogs(generation);
    });
  }
}
