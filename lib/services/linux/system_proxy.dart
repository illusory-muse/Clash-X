import 'package:flutter/foundation.dart' show mapEquals;

import '../system_proxy.dart';

/// GSettings exposes effective values as GVariants. Read only the keys we
/// manage: in particular, never use `list-recursively` (includes passwords).
class LinuxProxy extends ProxyBackend {
  LinuxProxy(this.run);

  final Future<String> Function(List<String> args) run;
  static const _service = 'org.gnome.system.proxy';
  static const _auth = 'http.use-authentication';
  static const _protocols = ['http', 'https', 'socks'];

  @override
  List<List<String>> get endpoints => [
    for (final protocol in _protocols)
      ['$protocol.host', '$protocol.port', if (protocol == 'http') _auth],
  ];

  @override
  List<String> get mode => const ['mode'];

  @override
  bool mayUseLoopback(ProxyValues live, List<String> endpoint, int port) =>
      live['mode'] == 'manual' &&
      isLoopbackProxyHost(live[endpoint[0]]) &&
      live[endpoint[1]] == port;

  List<String> _args(String key) {
    final parts = key.split('.');
    return [
      parts.length == 1 ? _service : '$_service.${parts.first}',
      parts.last,
    ];
  }

  @override
  Future<ProxyServices> read(Set<String>? services) async {
    final values = <String, Object?>{};
    for (final key in [...mode, ...endpoints.expand((group) => group)]) {
      final value = (await run(['get', ..._args(key)])).trim();
      if (key == _auth) {
        checkProxyState(value == 'true' || value == 'false');
        values[key] = value == 'true';
      } else if (key.endsWith('.port')) {
        final port = int.tryParse(value);
        checkProxyState(port != null && port >= 0 && port <= 65535);
        values[key] = port;
      } else {
        checkProxyState(
          value.length >= 2 && value.startsWith("'") && value.endsWith("'"),
        );
        values[key] = value.substring(1, value.length - 1);
      }
    }
    return {_service: values};
  }

  @override
  ProxyValues takeover(String service, ProxyValues original, int port) {
    checkProxyState(
      service == _service &&
          original[_auth] is bool &&
          const ['none', 'auto', 'manual'].contains(original['mode']),
    );
    for (final protocol in _protocols) {
      final oldPort = original['$protocol.port'];
      checkProxyState(
        validProxyHost(original['$protocol.host']) &&
            oldPort is int &&
            oldPort >= 0 &&
            oldPort <= 65535,
      );
    }
    // The automatic configuration URL is not rewritten, even in auto mode.
    return {
      _auth: false,
      for (final protocol in _protocols) ...{
        '$protocol.host': '127.0.0.1',
        '$protocol.port': port,
      },
      'mode': 'manual',
    };
  }

  @override
  Future<void> write(ProxyServices expected, ProxyServices next) async {
    final before = expected[_service]!;
    final target = next[_service]!;
    checkProxyUnchanged(mapEquals(before, (await read(null))[_service]));
    // Never expose the saved HTTP credentials to the loopback proxy. Restore
    // automatic/none mode before changing the dormant manual addresses.
    for (final key in [
      if (target['mode'] != 'manual') 'mode',
      if (target[_auth] == false) _auth,
      for (final protocol in _protocols) ...[
        '$protocol.host',
        '$protocol.port',
      ],
      if (target[_auth] == true) _auth,
      if (target['mode'] == 'manual') 'mode',
    ]) {
      final value = target[key];
      if (before[key] == value) continue;
      if (key == _auth && value == true) {
        final current = (await read(null))[_service]!;
        checkProxyUnchanged(
          current['http.host'] == target['http.host'] &&
              current['http.port'] == target['http.port'],
        );
      }
      await run([
        'set',
        ..._args(key),
        value is String ? "'$value'" : '$value',
      ]);
      // gsettings may report a successful process exit despite a denied
      // dconf commit. Confirm the guard before touching the HTTP endpoint.
      if (key == _auth && value == false) {
        checkProxyState(
          (await run(['get', ..._args(_auth)])).trim() == 'false',
        );
      }
    }
  }
}
