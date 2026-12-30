import 'dart:convert';

import '../models/models.dart';
import '../utils/profile_yaml.dart';
import 'runtime_yaml.dart';

const defaultMixedPort = 7890;
const _runtimeFakeIPRange = '198.18.0.1/16';
const runtimeIPv6BlockRule = 'IP-CIDR6,::/0,REJECT,no-resolve';
const _runtimeKeyOrder = [
  // Basic runtime.
  'mixed-port',
  'allow-lan',
  'mode',
  'log-level',
  'ipv6',
  'external-controller',
  'secret',
  'profile',
  'unified-delay',
  'find-process-mode',
  'tcp-concurrent',
  'global-ua',
  'interface-name',
  'routing-mark',
  // Network enhancement.
  'sniffer',
  'tun',
  'dns',
  'ntp',
  'hosts',
  'geox-url',
  'geo-auto-update',
  'geo-update-interval',
  'experimental',
  // Proxy resources.
  'proxy-providers',
  'proxies',
  'proxy-groups',
  // Routing rules.
  'rule-providers',
  'sub-rules',
  'rules',
];

void _prepareTunDns(Map<String, dynamic> config, {required bool android}) {
  final source = config['dns'];
  if (!android &&
      source != null &&
      (source is! Map || source['enable'] == false)) {
    return;
  }
  // Android reuses this snapshot when enabling VPN. Its DNS must match
  // VpnService's address 198.18.0.1/30 and resolver 198.18.0.2.
  const fakeIp = {'enable': true, 'enhanced-mode': 'fake-ip'};
  config['dns'] = <String, dynamic>{
    if (!android) ...fakeIp,
    'default-nameserver': ['223.5.5.5', '119.29.29.29'],
    'nameserver': [
      'https://doh.pub/dns-query',
      'https://dns.alidns.com/dns-query',
    ],
    if (source is Map<String, dynamic>) ...source,
    if (android) ...fakeIp,
    'fake-ip-range': _runtimeFakeIPRange,
  };
}

/// Address Mihomo will actually bind for the mixed listener.
String runtimeBindHost(Profile? profile) => '127.0.0.1';

bool runtimeUnifiedDelay(Profile? profile) => profile?.unifiedDelay ?? false;

// Profile/subscription YAML is user input. Keep proxy behavior intact, but
// never let it expose listeners/control surfaces or change host privileges.
void _sanitizeRuntime(Map<String, dynamic> config) {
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
    'iptables',
    'ntp',
    'tls',
    'external-controller',
    'external-controller-tls',
    'external-controller-unix',
    'external-controller-pipe',
    'external-controller-cors',
    'external-controller-routing-mark',
    'external-ui',
    'external-ui-name',
    'external-ui-url',
    'external-doh-server',
    'secret',
  ]) {
    config.remove(key);
  }
  final dns = config['dns'];
  if (dns is Map) {
    dns.remove('listen');
    // Mihomo derives the TUN IPv4 address from dns.fake-ip-range. Pin it to
    // one range so profile switches and live TUN toggles keep a stable address.
    dns['fake-ip-range'] = _runtimeFakeIPRange;
  }
  for (final section in const ['proxy-providers', 'rule-providers']) {
    final providers = config[section];
    if (providers is! Map) continue;
    for (final key in providers.keys.toList()) {
      final provider = providers[key];
      if (provider is! Map) continue;
      try {
        _normalizeProviderFields(provider);
      } on FormatException {
        providers.remove(key);
        continue;
      }
      if (provider['type'] != 'file') {
        provider.remove('path');
      } else if (!_safeProviderPath(provider['path'])) {
        providers.remove(key);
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

// Mihomo matches this key case-insensitively. Keep one deterministic value
// instead of rejecting the whole profile over an ambiguous duplicate.
void _normalizeGroupFallbacks(Object? groups) {
  if (groups is! List) return;
  for (final group in groups.whereType<Map>()) {
    final keys = group.keys
        .where((key) => key.toString().toLowerCase() == 'empty-fallback')
        .toList();
    if (keys.length <= 1) continue;
    keys.sort((a, b) => a.toString().compareTo(b.toString()));
    var keep = keys.first;
    for (final key in keys) {
      if (key.toString() == 'empty-fallback') keep = key;
    }
    for (final key in keys) {
      if (key != keep) group.remove(key);
    }
  }
}

// The outer ipv6 flag is the single policy switch. DNS IPv6 follows it and
// IPv6 destinations are rejected before user rules when it is disabled.
void _applyIPv6Policy(Map<String, dynamic> config) {
  final ipv6 = config['ipv6'] == true;
  config['ipv6'] = ipv6;
  final dns = config['dns'];
  if (dns is Map) dns['ipv6'] = ipv6;
  if (ipv6) return;
  final rules = config['rules'];
  if (rules == null) {
    config['rules'] = [runtimeIPv6BlockRule];
    return;
  }
  if (rules is! List) return; // Leave malformed rules for native validation.
  if (rules.isNotEmpty && rules.first == runtimeIPv6BlockRule) return;
  rules.insert(0, runtimeIPv6BlockRule);
}

Map<String, dynamic> _orderRuntimeFields(Map<String, dynamic> config) {
  final ordered = <String, dynamic>{};
  for (final key in _runtimeKeyOrder) {
    if (config.containsKey(key)) ordered[key] = config[key];
  }
  for (final entry in config.entries) {
    if (!ordered.containsKey(entry.key)) ordered[entry.key] = entry.value;
  }
  return ordered;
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
  _sanitizeRuntime(config);
  _normalizeGroupFallbacks(config['proxy-groups']);
  config['mode'] = routing.mode;
  config['mixed-port'] = mixedPort ?? defaultMixedPort;
  // Preserve the client's IPv4 default. Mihomo otherwise enables IPv6.
  config.putIfAbsent('ipv6', () => false);

  if (isAndroid || routing.tunEnabled) {
    _prepareTunDns(config, android: isAndroid);
  }
  if (isAndroid) {
    // A TUN descriptor belongs to one native start, not the saved YAML.
    config['tun'] = {'enable': false};
  } else {
    final existingTun = config['tun'];
    final tun = <String, dynamic>{
      if (routing.tunEnabled) ...{
        'stack': 'mixed',
        'dns-hijack': ['any:53'],
      },
      if (existingTun is Map<String, dynamic>) ...existingTun,
      'enable': routing.tunEnabled,
    }..remove('file-descriptor');
    if (routing.tunEnabled) {
      tun['inet6-address'] = ['fdfe:dcba:9876::1/126'];
    } else {
      tun.remove('inet6-address');
    }
    config['tun'] = tun;
  }
  _applyIPv6Policy(config);

  return encodeRuntimeYaml(_orderRuntimeFields(config));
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
