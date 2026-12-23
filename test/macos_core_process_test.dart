import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clashx/models/models.dart';
import 'package:clashx/services/macos/core_process.dart';
import 'package:clashx/services/platform_adapter_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('launch PID must identify a real background process', () {
    for (final value in ['', '0', '1', '-1', '9999999999', '123\nother']) {
      expect(
        () => MacCoreProcess.fromLaunch(ProcessResult(42, 0, value, '')),
        throwsA(isA<CoreException>()),
      );
    }
    expect(
      () => MacCoreProcess.fromLaunch(ProcessResult(42, 1, '123', 'cancelled')),
      throwsA(isA<CoreException>()),
    );
    expect(
      MacCoreProcess.fromLaunch(ProcessResult(42, 0, '123\n', '')).pid,
      123,
    );
  });

  if (!Platform.isMacOS && !Platform.isLinux) return;

  test('a live process is not mistaken for an exited one', () async {
    final current = MacCoreProcess.fromLaunch(ProcessResult(42, 0, '$pid', ''));
    expect(await current.exited, isFalse);
    await expectLater(
      current.waitForExit(timeout: Duration.zero),
      throwsA(
        isA<CoreException>().having(
          (e) => e.message,
          'reason',
          contains('仍在退出'),
        ),
      ),
    );
  });

  test(
    'a reoccupied controller port does not keep an exited core alive',
    () async {
      if (await PlatformAdapter.findCoreBinary() == null) {
        markTestSkipped('Set CLASHX_CORE_BIN to a native core executable');
        return;
      }
      final occupied = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => occupied.close(force: true));
      final controller = '127.0.0.1:${occupied.port}';
      var requests = 0;
      occupied.listen((request) {
        requests++;
        request.response.statusCode = 401;
        request.response.close();
      });
      final exited = await Process.run('/bin/sh', ['-c', 'exit 0']);
      final oldCore = MacCoreProcess.fromLaunch(
        ProcessResult(0, 0, '${exited.pid}', ''),
      );
      expect(await oldCore.exited, isTrue);
      final original = Directory.current;
      final home = await Directory.systemTemp.createTemp('cx-mac-port');
      addTearDown(() async {
        PlatformAdapter.macLaunchOverride = null;
        PlatformAdapter.disposeAll();
        Directory.current = original;
        await home.delete(recursive: true);
      });
      PlatformAdapter.macLaunchOverride = (_, _) async => oldCore;
      await PlatformAdapter.launchCore(
        homeDir: home.path,
        configPath: '${home.path}/runtime.yaml',
        controller: controller,
        secret: 'test-only',
        elevated: true,
        onExit: () {},
      );
      expect(await PlatformAdapter.coreExited(controller), isTrue);
      await PlatformAdapter.stopCore(
        controller: controller,
        secret: 'test-only',
      );
      expect(PlatformAdapter.corePid(controller), isNull);
      expect(requests, 0);
    },
  );

  test('background core cancels a slow probe on authenticated shutdown', () async {
    final bin = Platform.environment['CLASHX_CORE_BIN'];
    if (bin == null) {
      markTestSkipped('Set CLASHX_CORE_BIN to a native core executable');
      return;
    }
    final original = Directory.current;
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final home = await Directory.systemTemp.createTemp("cx mac's \$test & ");
    final config = File('${home.path}/runtime.yaml');
    await config.writeAsString(
      'mixed-port: 0\ntun: {enable: false}\nrules: ["MATCH,DIRECT"]\n',
    );
    final port = await PlatformAdapter.pickFreePort();
    final controller = '127.0.0.1:$port';
    final random = Random.secure();
    final secret = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final received = Completer<HttpRequest>();
    slow.listen(received.complete);
    MacCoreProcess? core;
    addTearDown(() async {
      PlatformAdapter.macLaunchOverride = null;
      Directory.current = original;
      await slow.close(force: true);
      client.close(force: true);
      try {
        await PlatformAdapter.stopCore(controller: controller, secret: secret);
      } finally {
        HttpOverrides.global = overrides;
        await home.delete(recursive: true);
      }
    });
    PlatformAdapter.macLaunchOverride = (binary, args) async {
      final command = MacCoreProcess.launchCommand(binary, args);
      // Use the production AppleScript quoting on Mac without a GUI authorization prompt.
      final result = Platform.isMacOS
          ? await Process.run('/usr/bin/osascript', [
              '-e',
              macAdminScript(
                command,
              ).replaceFirst(' with administrator privileges', ''),
            ])
          : await Process.run('/bin/sh', ['-c', command]);
      return core = MacCoreProcess.fromLaunch(result);
    };
    await PlatformAdapter.launchCore(
      homeDir: home.path,
      configPath: config.path,
      controller: controller,
      secret: secret,
      elevated: true,
      onExit: () {},
    );
    Future<HttpClientResponse> get(
      String path, [
      Map<String, String>? query,
    ]) async {
      final request = await client.getUrl(Uri.http(controller, path, query));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      return request.close();
    }

    final clock = Stopwatch()..start();
    while (true) {
      try {
        final response = await get('/cx/info');
        expect(response.statusCode, 200);
        final info = jsonDecode(await response.transform(utf8.decoder).join());
        expect(info['pid'], core!.pid);
        expect(PlatformAdapter.corePid(controller), core!.pid);
        expect(await PlatformAdapter.coreExited(controller), isFalse);
        break;
      } on SocketException {
        if (clock.elapsed >= const Duration(seconds: 10)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    await expectLater(
      PlatformAdapter.stopCore(controller: controller, secret: 'wrong-secret'),
      throwsA(
        isA<CoreException>().having(
          (error) => error.message,
          'reason',
          contains('401'),
        ),
      ),
    );
    expect(await core!.exited, isFalse);
    Future<int?> probe() async {
      try {
        final response = await get('/proxies/DIRECT/delay', {
          'url': 'http://127.0.0.1:${slow.port}/slow',
          'timeout': '20000',
        });
        await response.drain<void>();
        return response.statusCode;
      } on HttpException {
        // The host may close the control socket before the 504 is flushed.
        return null;
      } on SocketException {
        return null;
      }
    }

    final result = probe();
    await received.future.timeout(const Duration(seconds: 4));
    // The target deliberately never replies. Stop must retire the outstanding
    // request before the probe deadline and wait for the real process to exit.
    await PlatformAdapter.stopCore(
      controller: controller,
      secret: secret,
    ).timeout(const Duration(seconds: 5));
    expect(
      await result.timeout(const Duration(seconds: 2)),
      anyOf(isNull, 504),
    );
    expect(await core!.exited, isTrue);
    expect(PlatformAdapter.corePid(controller), isNull);
  });
}
