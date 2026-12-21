import 'package:yaml/yaml.dart';

import '../models/models.dart';
import '../utils/profile_yaml.dart';
import 'runtime_yaml.dart';

Map<String, dynamic> _defaultTunDns() => {
  'enable': true,
  'ipv6': false,
  'enhanced-mode': 'fake-ip',
  'fake-ip-range': '198.18.0.1/16',
  'default-nameserver': ['223.5.5.5', '119.29.29.29'],
  'nameserver': [
    'https://doh.pub/dns-query',
    'https://dns.alidns.com/dns-query',
  ],
};

/// Address Mihomo will actually bind for the mixed listener.
String runtimeBindHost(Profile? profile) {
  Map<String, dynamic>? config;
  try {
    config = profile == null ? null : tryParseYamlMap(profile.rawYaml);
  } on FormatException {
    return '127.0.0.1';
  }
  if (config?['allow-lan'] != true) return '127.0.0.1';
  final raw = config?['bind-address'];
  if (raw == 'localhost') return '127.0.0.1';
  if (raw is! String || raw.trim().isEmpty || raw.trim() == '*') {
    return '0.0.0.0';
  }
  return raw.trim();
}

/// The mixed listener explicitly requested by a profile, if it is bindable.
int? runtimeMixedPort(Profile? profile) {
  Map<String, dynamic>? config;
  try {
    config = profile == null ? null : tryParseYamlMap(profile.rawYaml);
  } on FormatException {
    return null;
  }
  final port = config?['mixed-port'];
  return port is int && port > 0 && port <= 65535 ? port : null;
}

/// Profiles may choose their listener; the app default only fills it in when absent.
bool runtimeUnifiedDelay(Profile? profile) {
  Map<String, dynamic>? config;
  try {
    config = profile == null ? null : tryParseYamlMap(profile.rawYaml);
  } on FormatException {
    return false;
  }
  return config?['unified-delay'] == true;
}

/// Generates the YAML submitted to the core without mutating the source profile.
String buildRuntimeConfig({
  required Profile? profile,
  required AppSettings settings,
  required bool isAndroid,
  int? mixedPort,
}) {
  final config = profile == null
      ? <String, dynamic>{
          'rules': ['MATCH,DIRECT'],
        }
      : tryParseYamlMap(profile.rawYaml);
  if (config == null || config.isEmpty) throw const FormatException('配置文件内容为空');
  // The local controller address and credentials are assigned in memory.
  for (final key in [
    'external-controller',
    'external-controller-tls',
    'external-controller-unix',
    'external-controller-pipe',
    'secret',
  ]) {
    config.remove(key);
  }
  config['mode'] = settings.mode;
  final port = mixedPort ?? runtimeMixedPort(profile) ?? settings.mixedPort;
  config['mixed-port'] = port;
  // Mihomo opens the individual inbound listeners before the mixed listener.
  for (final key in ['port', 'socks-port', 'redir-port', 'tproxy-port']) {
    if (config[key] == port) config.remove(key);
  }
  config.putIfAbsent('log-level', () => 'info');
  config.putIfAbsent('allow-lan', () => false);
  config.putIfAbsent('ipv6', () => false);
  config.putIfAbsent('unified-delay', () => false);

  if (isAndroid) {
    // Local mode and VPN reuse this file. Prepare DNS before the native
    // session enables TUN, or its DNS hijack has no resolver to forward to.
    final dns = _defaultTunDns();
    final existingDns = config['dns'];
    if (existingDns is Map<String, dynamic>) {
      dns.addAll(existingDns);
    }
    dns['enable'] = true;
    // Keep the TUN address derived by mihomo deterministic and aligned with
    // the Android VpnService address 198.18.0.1/30 + DNS 198.18.0.2.
    dns['enhanced-mode'] = 'fake-ip';
    dns['fake-ip-range'] = '198.18.0.1/16';
    config['dns'] = dns;
    // A TUN descriptor belongs to one native start, not the saved YAML.
    config['tun'] = {'enable': false};
  } else if (settings.tunEnabled) {
    final existingTun = config['tun'];
    final tun = <String, dynamic>{
      'stack': 'mixed',
      'auto-route': true,
      'auto-detect-interface': true,
      'dns-hijack': ['any:53'],
      if (existingTun is Map<String, dynamic>) ...existingTun,
    };
    tun['enable'] = true;
    tun.remove('file-descriptor');
    config['tun'] = tun;
    final existingDns = config['dns'];
    if (existingDns == null) {
      config['dns'] = _defaultTunDns();
    } else if (existingDns is Map<String, dynamic>) {
      config['dns'] = {..._defaultTunDns(), ...existingDns};
    }
  } else {
    final tun = config['tun'];
    config['tun'] = {if (tun is Map<String, dynamic>) ...tun, 'enable': false}
      ..remove('file-descriptor');
  }

  return encodeRuntimeYaml(config);
}

/// Android's mode endpoint changes only the mode, not the active profile.
String runtimeWithMode(String current, String mode) {
  final root = loadYamlNode(current);
  final field = root is YamlMap ? root.nodes['mode'] : null;
  if (field is! YamlScalar || field.value is! String) {
    throw const FormatException('运行时配置缺少有效的模式');
  }
  return current.replaceRange(
    field.span.start.offset,
    field.span.end.offset,
    mode,
  );
}

String? validateProfileYaml(String source) {
  try {
    final root = tryParseYamlMap(source);
    return root == null || root.isEmpty ? '配置内容不能为空' : null;
  } on FormatException catch (e) {
    return e.message;
  }
}
