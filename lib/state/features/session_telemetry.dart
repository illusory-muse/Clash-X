import 'dart:async';

import '../../services/mihomo_api.dart';
import '../../services/mihomo_stream_client.dart';

/// Owns display-only subscriptions. Losing visibility never changes the core
/// lifecycle, the selected profile, or the native VPN notification.
class SessionTelemetry {
  SessionTelemetry({
    required MihomoStreamClient streams,
    required this.onTraffic,
    required this.onLog,
    required this.onNetwork,
    required this.pollConnections,
    required this.pollMetadata,
  }) : _streams = streams;

  final MihomoStreamClient _streams;
  final void Function(Map<String, dynamic>) onTraffic;
  final void Function(Map<String, dynamic>) onLog;
  final void Function(Map<String, dynamic>) onNetwork;
  final void Function() pollConnections;
  final void Function() pollMetadata;
  Timer? _connections;
  Timer? _metadata;
  int _generation = 0;
  int? _networkRevision;
  bool get active => _connections != null;

  void start(MihomoApi api) {
    if (active) return;
    final generation = ++_generation;
    void Function(Map<String, dynamic>) deliver(
      void Function(Map<String, dynamic>) handler,
    ) => (event) {
      if (generation == _generation) handler(event);
    };
    _streams.start(
      secret: api.secret,
      trafficUri: api.wsUri('/cx/traffic'),
      logsUri: api.wsUri('/cx/logs'),
      networkUri: api.wsUri('/cx/network'),
      onTraffic: deliver(onTraffic),
      onLog: deliver(onLog),
      onNetwork: deliver(_networkEvent),
    );
    _connections = Timer.periodic(
      const Duration(seconds: 2),
      (_) => pollConnections(),
    );
    _metadata = Timer.periodic(
      const Duration(seconds: 4),
      (_) => pollMetadata(),
    );
  }

  // The first frame is a baseline. A later baseline with a different
  // revision means we missed a change while hidden or reconnecting.
  void _networkEvent(Map<String, dynamic> event) {
    final revision = event['revision'];
    if (revision is! int || revision == _networkRevision) return;
    final previous = _networkRevision;
    _networkRevision = revision;
    final reason = event['reason'];
    if (previous != null || reason is String && reason.isNotEmpty) {
      onNetwork(event);
    }
  }

  void pause() {
    if (!active) return;
    _generation++;
    _connections!.cancel();
    _metadata!.cancel();
    _connections = null;
    _metadata = null;
    _streams.stop();
  }

  void stop() {
    pause();
    _networkRevision = null;
  }
}
