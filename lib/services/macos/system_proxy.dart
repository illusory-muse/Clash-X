import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show mapEquals;

import '../../models/models.dart' show CoreException;
import '../system_proxy.dart';

part 'proxy_preferences.dart';

enum MacProxyEndpoint { authenticated }

/// Use SystemConfiguration rather than `networksetup -set...`: the latter
/// enables a proxy even when restoring an old, disabled endpoint and cannot
/// reliably put a missing host/port back. Service IDs survive renames.
class MacProxy extends ProxyBackend {
  MacProxy({this.query = _read, this.commit = _write});

  final Future<ProxyServices> Function(Set<String>?) query;
  final Future<void> Function(ProxyServices, ProxyServices) commit;
  static const _protocols = ['HTTP', 'HTTPS', 'SOCKS'];
  static const _automatic = [
    'ProxyAutoConfigEnable',
    'ProxyAutoDiscoveryEnable',
  ];
  static const _local = '127.0.0.1';

  @override
  List<List<String>> get endpoints => [
    for (final name in _protocols)
      ['${name}Enable', '${name}Proxy', '${name}Port'],
  ];

  @override
  List<String> get mode => _automatic;

  @override
  bool mayUseLoopback(ProxyValues live, List<String> endpoint, int port) {
    // SystemConfiguration hides authenticated hosts from the restore logic.
    // A matching active port therefore needs manual confirmation.
    final host = live[endpoint[1]];
    return live[endpoint[0]] == 1 &&
        live[endpoint[2]] == port &&
        (host == MacProxyEndpoint.authenticated || isLoopbackProxyHost(host));
  }

  @override
  Future<ProxyServices> read(Set<String>? services) => query(services);

  @override
  ProxyValues takeover(String service, ProxyValues original, int port) {
    checkProxyState(service.isNotEmpty);
    for (final entry in original.entries) {
      final value = entry.value;
      if (value == null) continue;
      checkProxyState(switch (entry.key) {
        final key when key.endsWith('Proxy') => validProxyHost(value),
        final key when key.endsWith('Port') =>
          value is int && value >= 0 && value <= 65535,
        _ => value == 0 || value == 1,
      });
    }
    return {
      for (final name in _protocols) ...{
        '${name}Enable': 1,
        '${name}Proxy': _local,
        '${name}Port': port,
      },
      for (final key in _automatic) key: original[key] == null ? null : 0,
    };
  }

  @override
  Future<void> write(ProxyServices expected, ProxyServices next) =>
      commit(expected, next);

  // Authorization may wait for the user. Keep both it and all native pointers
  // off the UI isolate. Never construct an elevated command from a backup.
  static Future<ProxyServices> _read(Set<String>? ids) =>
      Isolate.run(() => using((arena) => _Preferences(arena).access(ids)));

  static Future<void> _write(ProxyServices expected, ProxyServices next) =>
      Isolate.run(() {
        using(
          (arena) => _Preferences(
            arena,
          ).access(next.keys.toSet(), expected: expected, next: next),
        );
      });
}
