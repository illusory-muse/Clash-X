import 'dart:convert';
import 'dart:io';

import 'package:clashx/services/mihomo_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'proxy selection has a five-second deadline across response chunks',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final api = MihomoApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        secret: 'test',
      );
      addTearDown(() async {
        api.close();
        await server.close(force: true);
      });

      final selections = <String>[];
      var chunks = 0;
      server.listen((request) async {
        expect(request.method, 'PUT');
        expect(request.uri.path, '/proxies/Group');
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        selections.add(body['name'] as String);
        final response = request.response;
        if (selections.length == 1) {
          // Keep resetting Dio's inactivity timeout, then leave the body open.
          response.bufferOutput = false;
          for (var i = 0; i < 3; i++) {
            if (i > 0) await Future<void>.delayed(const Duration(seconds: 2));
            response.write(' ');
            await response.flush();
            chunks++;
          }
          return;
        }
        response.statusCode = HttpStatus.noContent;
        await response.close();
      });

      final watch = Stopwatch()..start();
      await expectLater(
        api.selectProxy('Group', 'A').timeout(const Duration(seconds: 8)),
        throwsA(
          isA<ApiException>().having((e) => e.isTimeout, 'isTimeout', true),
        ),
      );
      watch.stop();
      expect(chunks, 3);
      expect(watch.elapsedMilliseconds, inInclusiveRange(4500, 6500));

      await api.selectProxy('Group', 'B').timeout(const Duration(seconds: 2));
      expect(selections, ['A', 'B']);
    },
  );
}
