import 'dart:math' show max;

import '../models/models.dart';

ConnectionRoute? _route(String name, String? type) => switch (type) {
  'Reject' || 'RejectDrop' => null,
  'Direct' || 'Compatible' || 'Pass' || 'PassRule' => ConnectionRoute.direct,
  null || '' => switch (name) {
    'REJECT' || 'REJECT-DROP' => null,
    'DIRECT' || 'COMPATIBLE' || 'PASS' || 'PASS-RULE' => ConnectionRoute.direct,
    _ => ConnectionRoute.proxy,
  },
  _ => ConnectionRoute.proxy,
};

List<ConnectionItem> parseConnections(
  Map<String, dynamic> data, {
  OutboundTypes types = const {},
  String? Function(String id, String? type)? resolveType,
}) {
  final rawList = data['connections'];
  final items = <ConnectionItem>[];
  if (rawList is! List) return items;
  for (final m in rawList) {
    if (m is! Map) continue;
    // Mihomo puts the actual outbound first, followed by its selector groups.
    final chain = switch (m['chains']) {
      [String name, ...] when name.isNotEmpty => name,
      _ => 'DIRECT',
    };
    final provider = switch (m['providerChains']) {
      [String name, ...] => name,
      _ => '',
    };
    final id = m['id']?.toString() ?? '';
    final type = types[(provider, chain)];
    final route = _route(chain, resolveType?.call(id, type) ?? type);
    if (route == null) continue;
    final meta = m['metadata'] is Map ? m['metadata'] as Map : const {};
    var host = meta['host']?.toString() ?? '';
    if (host.isEmpty) host = meta['destinationIP']?.toString() ?? '未知目标';
    final portRaw = meta['destinationPort'];
    final port = portRaw is num
        ? portRaw.toInt()
        : int.tryParse('${portRaw ?? ''}') ?? 0;
    final destIp = meta['destinationIP']?.toString() ?? '';
    if (host == destIp && destIp.contains(':') && port > 0) {
      host = '[$host]:$port';
    } else if (port > 0) {
      host = '$host:$port';
    }
    final network = (meta['network']?.toString() ?? 'tcp').toUpperCase();
    var process = meta['process']?.toString().trim() ?? '';
    if (process.isEmpty) {
      final path = meta['processPath']?.toString() ?? '';
      process = path.substring(
        1 + max(path.lastIndexOf('/'), path.lastIndexOf('\\')),
      );
    }
    if (process.isEmpty) process = '未知进程';
    final rulePayload = m['rulePayload'];
    final ruleText =
        '${m['rule'] ?? ''}${rulePayload != null && '$rulePayload'.isNotEmpty ? '($rulePayload)' : ''}';
    items.add(
      ConnectionItem(
        id: id,
        host: host,
        network: network,
        process: process,
        chain: chain,
        rule: ruleText,
        download: (m['download'] as num?)?.toInt() ?? 0,
        upload: (m['upload'] as num?)?.toInt() ?? 0,
        start: DateTime.tryParse(m['start']?.toString() ?? ''),
        route: route,
      ),
    );
  }
  return items;
}
