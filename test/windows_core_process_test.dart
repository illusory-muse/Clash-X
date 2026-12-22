import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:clashx/services/platform_adapter_io.dart';
import 'package:clashx/services/windows/core_process.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:win32/win32.dart' as win;

void main() {
  const home = r"D:\应用程序\Clash-X UI12 Preview\用户 A's ($1) & VPN\core";
  const args = [
    '--home',
    home,
    '--config',
    '$home\\runtime.yaml',
    '--controller',
    '127.0.0.1:61615',
    '--secret',
    'dummy',
    '--parent-pid',
    '123',
    '--log-file',
    '$home\\core.log',
  ];

  test(
    'the spaced Windows core paths are individual arguments, not script tokens',
    () {
      expect(
        windowsParameters(args),
        '"--home" "$home" "--config" "$home\\runtime.yaml" '
        '"--controller" "127.0.0.1:61615" "--secret" "dummy" '
        '"--parent-pid" "123" "--log-file" "$home\\core.log"',
      );
      expect(() => windowsParameters(['a\x00b']), throwsFormatException);
    },
  );

  if (!Platform.isWindows) return;

  test(
    'CommandLineToArgvW preserves the exact arguments passed to ShellExecuteExW',
    () {
      final values = [
        ...args,
        '',
        r'C:\end with slash\',
        r'embedded\"quote',
        'two\twords',
      ];
      using((arena) {
        final count = arena<Int32>();
        final command = 'core.exe ${windowsParameters(values)}';
        final argv = win.CommandLineToArgv(
          command.toNativeUtf16(allocator: arena),
          count,
        );
        expect(argv, isNot(nullptr));
        try {
          expect([
            for (var i = 1; i < count.value; i++) argv[i].toDartString(),
          ], values);
        } finally {
          win.LocalFree(argv);
        }
      });
    },
  );

  test(
    'Windows shell tracks the real core through startup, shutdown and early exit',
    () async {
      final binary = Platform.environment['CLASHX_CORE_BIN'];
      if (binary == null) {
        markTestSkipped('Set CLASHX_CORE_BIN to a Windows core executable');
        return;
      }
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final temp = await Directory.systemTemp.createTemp('cx-core ');
      addTearDown(() => temp.delete(recursive: true));
      final directory = await Directory(
        '${temp.path}\\应用数据\\Clash-X UI12 Preview\\core',
      ).create(recursive: true);
      final config = File('${directory.path}\\runtime.yaml');
      final log = File('${directory.path}\\core.log');
      final address = '127.0.0.1:${await PlatformAdapter.pickFreePort()}';
      final random = Random.secure();
      final token = base64Url.encode(
        List.generate(24, (_) => random.nextInt(256)),
      );
      final ticket = File('${directory.path}\\credential');
      await PlatformAdapter.writeText(ticket.path, token);
      Future<WindowsCoreProcess> start() => WindowsCoreProcess.start(
        binary: binary,
        directory: directory.path,
        args: PlatformAdapter.coreArguments(
          homeDir: directory.path,
          configPath: config.path,
          controller: address,
          secretFile: ticket.path,
        ),
        elevated: false,
      );
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      Future<int> request(
        String method,
        String path, {
        bool auth = true,
      }) async {
        const timeout = Duration(seconds: 2);
        final req = await client
            .openUrl(method, Uri.parse('http://$address$path'))
            .timeout(timeout);
        if (auth) {
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        final response = await req.close().timeout(timeout);
        await response.drain<void>().timeout(timeout);
        return response.statusCode;
      }

      Future<void> waitUntil(Future<bool> Function() ready) async {
        final timer = Stopwatch()..start();
        while (!await ready()) {
          if (timer.elapsed > const Duration(seconds: 10)) {
            fail('Windows core did not reach expected state');
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
      }

      await config.writeAsString(
        'mixed-port: 0\ntun:\n  enable: false\nrules:\n  - MATCH,DIRECT\n',
      );
      final running = await start();
      try {
        expect(running.pid, greaterThan(0));
        await waitUntil(() async {
          expect(running.exitCode, isNull);
          try {
            return await request('GET', '/version') == 200;
          } on SocketException {
            return false;
          }
        });
        expect(await log.exists(), isTrue);
        expect(await request('GET', '/version', auth: false), 401);
      } finally {
        try {
          if (!running.exited) await request('POST', '/cx/shutdown');
          await waitUntil(() async => running.exited);
          expect(running.exitCode, 0);
        } finally {
          if (!running.exited) Process.killPid(running.pid);
          running.close();
        }
      }
      running.close();
      expect(() => running.pid, throwsStateError);
      expect(() => running.exited, throwsStateError);
      await config.writeAsString('bad: [');
      final failed = await start();
      try {
        await waitUntil(() async => failed.exited);
        expect(failed.exitCode, 2);
      } finally {
        if (!failed.exited) Process.killPid(failed.pid);
        failed.close();
      }
    },
  );
}
