import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/services/mihomo_stream_client.dart';
import 'package:clashx/state/features/session_telemetry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'native telemetry bypasses proxy settings and keeps credentials out of URLs',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final streams = MihomoStreamClient();
      final api = MihomoApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        secret: 'local-fixture',
      );
      final sockets = <WebSocket>[];
      final received = <String>{};
      final ready = Completer<void>();
      var proxyLookups = 0;
      void event(Map<String, dynamic> value) {
        received.add(value['path'] as String);
        if (received.length == 3) ready.complete();
      }

      final telemetry = SessionTelemetry(
        streams: streams,
        onTraffic: event,
        onLog: event,
        onNetwork: event,
        pollConnections: () {},
        pollMetadata: () {},
      );
      addTearDown(() async {
        telemetry.stop();
        api.close();
        await server.close(force: true);
        for (final socket in sockets) {
          await socket.close();
        }
      });
      server.listen((request) async {
        expect(request.uri.queryParameters, isEmpty);
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer local-fixture',
        );
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((_) {});
        socket.add(
          jsonEncode({
            'path': request.uri.path,
            if (request.uri.path == '/cx/network') ...{
              'revision': 1,
              'reason': 'system',
            },
          }),
        );
      });
      await HttpOverrides.runZoned(
        () async {
          telemetry.start(api);
          await ready.future.timeout(const Duration(seconds: 5));
        },
        findProxyFromEnvironment: (uri, env) {
          proxyLookups++;
          return 'PROXY 127.0.0.1:1';
        },
      );
      expect(proxyLookups, 0);
      expect(received, {'/cx/traffic', '/cx/logs', '/cx/network'});
      expect(sockets, hasLength(3));
    },
  );
}
