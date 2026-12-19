import '../models/models.dart';

List<ConnectionItem> parseConnections(Map<String, dynamic> data) {
  final rawList = data['connections'];
  final items = <ConnectionItem>[];
  if (rawList is! List) return items;
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final m = Map<String, dynamic>.from(raw);
    final meta = m['metadata'] is Map
        ? Map<String, dynamic>.from(m['metadata'] as Map)
        : <String, dynamic>{};
    final chains =
        (m['chains'] as List?)?.map((e) => e.toString()).toList() ?? [];
    final chain = chains.isNotEmpty ? chains.first : 'DIRECT';
    final upperChain = chain.toUpperCase();
    final isProxy =
        chain.isNotEmpty &&
        upperChain != 'DIRECT' &&
        upperChain != 'REJECT' &&
        upperChain != 'REJECT-DROP' &&
        upperChain != 'PASS';
    var host = meta['host']?.toString() ?? '';
    if (host.isEmpty) host = meta['destinationIP']?.toString() ?? '未知目标';
    final portRaw = meta['destinationPort'];
    final port = portRaw is num
        ? portRaw.toInt()
        : int.tryParse('${portRaw ?? ''}') ?? 0;
    final destIp = meta['destinationIP']?.toString() ?? '';
    if (meta['host'] != null &&
        host == destIp &&
        destIp.contains(':') &&
        port > 0) {
      host = '[$host]:$port';
    } else if (port > 0) {
      host = '$host:$port';
    }
    final network = (meta['network']?.toString() ?? 'tcp').toUpperCase();
    var process = '';
    final processPath = meta['processPath']?.toString() ?? '';
    if (processPath.isNotEmpty) {
      process = processPath.replaceAll('\\', '/').split('/').last;
    }
    if (process.isEmpty) process = '未知进程';
    final rulePayload = m['rulePayload'];
    final ruleText =
        '${m['rule'] ?? ''}${rulePayload != null && '$rulePayload'.isNotEmpty ? '($rulePayload)' : ''}';
    items.add(
      ConnectionItem(
        id: m['id']?.toString() ?? '',
        host: host,
        network: network,
        process: process,
        chain: chain,
        rule: ruleText,
        download: (m['download'] as num?)?.toInt() ?? 0,
        upload: (m['upload'] as num?)?.toInt() ?? 0,
        start: DateTime.tryParse(m['start']?.toString() ?? ''),
        isProxy: isProxy,
      ),
    );
  }
  return items;
}

String connectionsSignature(List<ConnectionItem> items) => items
    .map((c) => '${c.id}|${c.host}|${c.chain}|${c.process}|${c.download}|${c.upload}')
    .join(';');
