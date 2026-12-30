import '../models/models.dart';

const Set<String> _builtInProxyNames = {
  'DIRECT',
  'REJECT',
  'REJECT-DROP',
  'PASS',
  'COMPATIBLE',
  'GLOBAL',
};

const Set<String> _builtInProxyTypes = {
  'Direct',
  'Reject',
  'RejectDrop',
  'Pass',
  'PassRule',
  'Compatible',
  'Dummy',
};

int? _latestDelay(Object? history) {
  if (history is! List) return null;
  for (var i = history.length - 1; i >= 0; i--) {
    if (history[i] case {'delay': num delay}) return delay.toInt();
  }
  return null;
}

const Set<String> _untestableProxyTypes = {
  'Reject',
  'RejectDrop',
  'Pass',
  'PassRule',
  'Compatible',
  'Dummy',
  'Unknown',
};

const Set<String> _untestableProxyNames = {'REJECT', 'REJECT-DROP', 'PASS'};

/// DIRECT, leaves and nested group entries are eligible for latency tests.
/// Nested groups are expanded into leaf probes by the store; reject/pass and
/// synthetic entries are never tested.
bool isLatencyTestable(ProxyEntry entry) =>
    !_untestableProxyTypes.contains(entry.type) &&
    !_untestableProxyNames.contains(entry.name.toUpperCase());

ProxyEntry parseProxyEntry(
  String name,
  Map<Object?, Object?> m, {
  String providerName = '',
}) {
  return ProxyEntry(
    name: name,
    type: m['type']?.toString() ?? '',
    now: m['now']?.toString() ?? '',
    all: (m['all'] as List?)?.map((e) => e.toString()).toList() ?? const [],
    delay: _latestDelay(m['history']),
    alive: m['alive'] != false,
    providerName: providerName,
  );
}

class ParsedProxies {
  ParsedProxies(this.entries, this.groups, this.outboundTypes);

  final OutboundTypes outboundTypes;
  final Map<String, ProxyEntry> entries;
  final List<ProxyGroup> groups;

  int get leafNodeCount => countLeafNodes(entries);
}

int countLeafNodes(Map<String, ProxyEntry> entries) => entries.values
    .where(
      (e) =>
          !e.isGroup &&
          !_builtInProxyNames.contains(e.name.toUpperCase()) &&
          !_builtInProxyTypes.contains(e.type),
    )
    .length;

/// Merges `/proxies` with non-Compatible entries from `/providers/proxies`.
///
/// Mihomo only lists config-defined proxies and groups under `/proxies`; nodes
/// coming from `proxy-providers` appear in each group's `all` list and in
/// `/providers/proxies`. Without merging them, provider nodes would lose their
/// protocol, delay and provider name, and provider healthchecks would 404.
ParsedProxies parseProxies(
  Map<String, dynamic> raw,
  Map<String, dynamic> providers,
  List<String> preferredGroupOrder,
) {
  final entries = <String, ProxyEntry>{};
  final types = <(String, String), String>{};
  raw.forEach((name, value) {
    if (value is! Map) return;
    final entry = parseProxyEntry(name, value);
    entries[name] = entry;
    types[('', name)] = entry.type;
  });

  providers.forEach((key, p) {
    if (p is! Map) return;
    final vehicle = p['vehicleType']?.toString() ?? '';
    if (vehicle == 'Compatible') return;
    final providerName = p['name']?.toString() ?? key;
    final list = p['proxies'];
    if (providerName.isEmpty || list is! List) return;
    for (final m in list) {
      if (m is! Map) continue;
      final nodeName = m['name']?.toString() ?? '';
      if (nodeName.isEmpty) continue;
      final entry = parseProxyEntry(nodeName, m, providerName: providerName);
      if (entry.isGroup) continue;
      types[(providerName, nodeName)] = entry.type;
      // Some adapters (notably Reject) omit their provider in connection
      // chains. Index the reported identity without displacing a local node.
      if (m['provider-name'] == '') {
        types.putIfAbsent(('', nodeName), () => entry.type);
      }
      final previous = entries[nodeName];
      if (previous == null) {
        entries[nodeName] = entry;
      } else if (previous.hasProvider &&
          previous.providerName != providerName) {
        // Group membership exposes bare names. Never send a health check to
        // an arbitrary provider when the member cannot be disambiguated.
        entries[nodeName] = ProxyEntry(name: nodeName, type: 'Unknown');
      }
    }
  });

  final groupNames = entries.values
      .where((e) => e.isGroup)
      .map((e) => e.name)
      .toSet();
  final hasGlobal = groupNames.remove('GLOBAL');
  final ordered = <String>{
    ...preferredGroupOrder.where(groupNames.contains),
    ...groupNames,
    if (hasGlobal) 'GLOBAL',
  };

  final groups = <ProxyGroup>[];
  for (final groupName in ordered) {
    final g = entries[groupName]!;
    final nodes = g.all.map((name) {
      final e = entries[name];
      if (e != null) return e;
      final guessed = name == 'DIRECT'
          ? 'Direct'
          : name == 'REJECT'
          ? 'Reject'
          : 'Unknown';
      return ProxyEntry(name: name, type: guessed);
    }).toList();
    groups.add(
      ProxyGroup(name: g.name, type: g.type, now: g.now, nodes: nodes),
    );
  }
  return ParsedProxies(entries, groups, types);
}
