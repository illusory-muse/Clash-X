import 'dart:convert';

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

const defaultMixedPort = 7890;

int? _validMixedPort(Object? value) =>
    value is int && value > 0 && value <= 65535 ? value : null;

Map<String, dynamic> _mergeTunDns(
  Map<String, dynamic>? existing, {
  bool forceFakeIp = false,
}) {
  final dns = existing ?? <String, dynamic>{};
  for (final entry in _defaultTunDns().entries) {
    dns.putIfAbsent(entry.key, () => entry.value);
  }
  if (forceFakeIp) {
    // Keep the TUN address derived by mihomo deterministic and aligned with
    // the Android VpnService address 198.18.0.1/30 + DNS 198.18.0.2.
    dns['enable'] = true;
    dns['enhanced-mode'] = 'fake-ip';
    dns['fake-ip-range'] = '198.18.0.1/16';
  }
  return dns;
}

/// Address Mihomo will actually bind for the mixed listener.
String runtimeBindHost(Profile? profile) {
  if (profile == null || profile.isSubscription || !profile.allowLan) {
    return '127.0.0.1';
  }
  final raw = profile.bindAddress;
  if (raw == 'localhost') return '127.0.0.1';
  if (raw == null || raw.trim().isEmpty || raw.trim() == '*') {
    return '0.0.0.0';
  }
  return raw.trim();
}

/// The mixed listener explicitly requested by a profile, if it is bindable.
int? runtimeMixedPort(Profile? profile) => _validMixedPort(profile?.mixedPort);

bool runtimeUnifiedDelay(Profile? profile) => profile?.unifiedDelay ?? false;

// Only local YAML can opt into new inbound services or privileged changes.
// Keep the original subscription intact for editing and sanitize the expanded
// document, including inherited fields, on every application and preview.
void _restrictSubscription(Map<String, dynamic> config) {
  config['allow-lan'] = false;
  for (final key in const [
    'bind-address',
    'port',
    'socks-port',
    'redir-port',
    'tproxy-port',
    'ss-config',
    'vmess-config',
    'listeners',
    'tunnels',
    'tuic-server',
    'authentication',
    'skip-auth-prefixes',
    'lan-allowed-ips',
    'lan-disallowed-ips',
    'tun',
    'iptables',
    'ntp',
    'tls',
    'external-controller-cors',
    'external-controller-routing-mark',
    'external-ui',
    'external-ui-name',
    'external-ui-url',
    'external-doh-server',
    'geox-url',
    'geo-auto-update',
    'interface-name',
    'routing-mark',
  ]) {
    config.remove(key);
  }
  final dns = config['dns'];
  if (dns is Map) dns.remove('listen');
  for (final section in const ['proxy-providers', 'rule-providers']) {
    final providers = config[section];
    if (providers is! Map) continue;
    for (final provider in providers.values.whereType<Map>()) {
      _normalizeProviderFields(provider);
      // Leave HTTP cache naming to the core, never the remote publisher.
      if (provider['type'] != 'file') {
        provider.remove('path');
      } else if (!_safeProviderPath(provider['path'])) {
        throw const FormatException('订阅中的文件提供程序路径无效，请检查后作为本地配置导入');
      }
    }
  }
}

bool _safeProviderPath(Object? path) {
  if (path is! String || path.trim().isEmpty || path.contains(':')) {
    return false;
  }
  final parts = path.replaceAll(r'\', '/').split('/');
  return parts.first.isNotEmpty &&
      !parts.contains('..') &&
      parts.last.trim().toLowerCase() != 'runtime.yaml';
}

// Match the host's policy in previews and Android recovery files. Mihomo's
// implicit COMPATIBLE endpoint would dial directly if a provider is empty.
void _normalizeEmptyFallback(Object? groups) {
  if (groups is! List) return;
  const field = 'empty-fallback';
  for (final group in groups.whereType<Map>()) {
    final keys = group.keys
        .where((key) => key.toString().toLowerCase() == field)
        .toList();
    if (keys.length > 1) {
      throw const FormatException('代理组的 empty-fallback 字段重复');
    }
    final key = keys.firstOrNull;
    if (key != null && key != field) group[field] = group.remove(key);
    final value = group[field];
    if (value == null || value is String && value.trim().isEmpty) {
      group[field] = 'REJECT';
    }
  }
}

/// Generates the YAML submitted to the core without mutating the source profile.
String buildRuntimeConfig({
  required Profile? profile,
  required RuntimeRouting routing,
  required bool isAndroid,
  int? mixedPort,
}) {
  final config = profile == null
      ? <String, dynamic>{
          'rules': ['MATCH,DIRECT'],
        }
      : tryParseYamlMap(profile.rawYaml);
  if (config == null || config.isEmpty) throw const FormatException('配置文件内容为空');
  if (profile?.isSubscription == true) _restrictSubscription(config);
  _normalizeEmptyFallback(config['proxy-groups']);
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
  config['mode'] = routing.mode;
  final port =
      mixedPort ?? _validMixedPort(config['mixed-port']) ?? defaultMixedPort;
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
    final existingDns = config['dns'];
    config['dns'] = _mergeTunDns(
      existingDns is Map<String, dynamic> ? existingDns : null,
      forceFakeIp: true,
    );
    // A TUN descriptor belongs to one native start, not the saved YAML.
    config['tun'] = {'enable': false};
  } else {
    final existingTun = config['tun'];
    config['tun'] = <String, dynamic>{
      if (routing.tunEnabled) ...{
        'stack': 'mixed',
        'auto-route': true,
        'auto-detect-interface': true,
        'dns-hijack': ['any:53'],
      },
      if (existingTun is Map<String, dynamic>) ...existingTun,
      'enable': routing.tunEnabled,
    }..remove('file-descriptor');
    if (routing.tunEnabled) {
      final existingDns = config['dns'];
      if (existingDns == null) {
        config['dns'] = _mergeTunDns(null);
      } else if (existingDns is Map<String, dynamic>) {
        config['dns'] = _mergeTunDns(existingDns);
      }
    }
  }

  return encodeRuntimeYaml(config);
}

const maxProfileBytes = 4 << 20;

// A UTF-16 code unit is at most three UTF-8 bytes. Only count near the limit.
bool exceedsUtf8Limit(String value, int limit) =>
    value.length > limit ||
    value.length > limit ~/ 3 && utf8.encode(value).length > limit;

String? validateProfileYaml(String source, {bool subscription = false}) {
  if (exceedsUtf8Limit(source, maxProfileBytes)) return '配置内容过大（最大 4 MB）';
  try {
    final root = tryParseYamlMap(source);
    if (root == null || root.isEmpty) return '配置内容不能为空';
    return subscription ? _subscriptionError(root) : null;
  } on FormatException catch (e) {
    return e.message;
  }
}

bool _nonblank(Object? value) => value is String && value.trim().isNotEmpty;

bool _named(Object? item) =>
    item is Map && _nonblank(item['name']) && _nonblank(item['type']);

// Match Mihomo's provider decoder on the expanded copy, never the original YAML.
void _normalizeProviderFields(Map provider) {
  for (final key in provider.keys.toList()) {
    final field = key.toString().toLowerCase();
    if (!const {'type', 'url', 'path'}.contains(field)) continue;
    if (key != field && provider.containsKey(field)) {
      throw FormatException('订阅提供程序的 $field 字段重复');
    }
    if (key != field) provider[field] = provider.remove(key);
  }
  // Mihomo ignores an unused null URL. Check after folding all keys so that
  // `url: null` and `URL: ...` are still rejected as duplicates.
  if (provider['url'] == null &&
      const {'inline', 'file'}.contains(provider['type'])) {
    provider.remove('url');
  }
  for (final field in const ['type', 'url', 'path']) {
    if (provider.containsKey(field) && provider[field] is! String) {
      throw FormatException('订阅提供程序的 $field 字段格式错误');
    }
  }
}

// Uri.tryParse normalizes an empty port away; the native provider policy rejects it.
final _emptyProviderPort = RegExp(
  r'^https?://[^/?#]*:(?:[/?#]|$)',
  caseSensitive: false,
);

bool _validProvider(Object? value, {required bool rules}) {
  if (value is! Map) return false;
  _normalizeProviderFields(value);
  switch (value['type']) {
    case 'http':
      final url = value['url'];
      if (url is! String || _emptyProviderPort.hasMatch(url)) return false;
      final uri = Uri.tryParse(url);
      return uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.port > 0 &&
          uri.port <= 65535;
    case 'file':
      return _safeProviderPath(value['path']);
    case 'inline':
      final items = value['payload'];
      return items is List &&
          items.isNotEmpty &&
          items.every(rules ? _nonblank : _named);
    default:
      return false;
  }
}

bool _validRule(Object? rule) {
  if (rule is! String) return false;
  final comma = rule.indexOf(',');
  if (comma <= 0 || rule.substring(comma + 1).trim().isEmpty) return false;
  final kind = rule.substring(0, comma).trim().toUpperCase();
  final second = rule.indexOf(',', comma + 1);
  if (kind == 'MATCH') {
    return second == -1 || rule.substring(comma + 1, second).trim().isNotEmpty;
  }
  return kind.isNotEmpty &&
      second > comma + 1 &&
      rule.substring(comma + 1, second).trim().isNotEmpty &&
      rule.substring(second + 1).trim().isNotEmpty;
}

// Validate the document *before* replacing even an inactive subscription.
// This is an ingress check, not a second implementation of Mihomo's parser:
// provider fetching and full protocol/target resolution belong to the core.
String? _subscriptionError(Map<String, dynamic> root) {
  const envelope = {'error', 'errors', 'message', 'code', 'status', 'success'};
  if (root.keys.any((key) => envelope.contains(key.toLowerCase()))) {
    return '订阅服务返回了状态或错误信息，请检查链接和有效期';
  }
  var usable = false;
  for (final key in const ['proxies', 'proxy-groups', 'rules']) {
    if (root[key] == null) continue;
    final items = root[key];
    if (items is! List || !items.every(key == 'rules' ? _validRule : _named)) {
      return '订阅中的 $key 格式错误';
    }
    if (items.isNotEmpty) usable = true;
  }
  for (final key in const ['proxy-providers', 'rule-providers']) {
    if (root[key] == null) continue;
    final providers = root[key];
    if (providers is! Map ||
        !providers.keys.every(_nonblank) ||
        !providers.values.every(
          (p) => _validProvider(p, rules: key == 'rule-providers'),
        )) {
      return '订阅中的 $key 格式错误';
    }
    if (providers.isNotEmpty) usable = true;
  }
  return usable ? null : '订阅中没有节点、代理组、提供程序或规则';
}
