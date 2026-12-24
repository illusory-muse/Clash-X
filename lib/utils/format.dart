import 'dart:convert';
import 'dart:math' as math;

import '../models/models.dart' show PerAppRules;

String errorText(Object error) {
  if (error is FormatException) return error.message;
  final text = error.toString();
  return text.startsWith('Exception: ') ? text.substring(11) : text;
}

class ValueUnit {
  const ValueUnit(this.value, this.unit);
  final String value;
  final String unit;
}

ValueUnit formatSpeed(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return const ValueUnit('0.0', 'KB/s');
  final kbps = bytesPerSecond / 1024;
  if (kbps >= 1024) {
    return ValueUnit((kbps / 1024).toStringAsFixed(2), 'MB/s');
  }
  return ValueUnit(kbps.round().toString(), 'KB/s');
}

ValueUnit formatBytesUnit(int bytes, {int decimals = 2}) {
  if (bytes <= 0) return ValueUnit('0.0', 'MB');
  const kb = 1024.0;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) {
    return ValueUnit((bytes / gb).toStringAsFixed(decimals), 'GB');
  }
  if (bytes >= mb) {
    return ValueUnit((bytes / mb).toStringAsFixed(1), 'MB');
  }
  if (bytes >= kb) {
    return ValueUnit((bytes / kb).toStringAsFixed(1), 'KB');
  }
  return ValueUnit(bytes.toString(), 'B');
}

String formatBytes(int bytes) {
  final v = formatBytesUnit(bytes, decimals: 2);
  return '${v.value} ${v.unit}';
}

String formatProfileSize(String yaml) {
  final kb = math.max(0.1, utf8.encode(yaml).length / 1024);
  return '${kb.toStringAsFixed(1)} KB';
}

String formatRelativeTime(DateTime time) {
  final diff = DateTime.now().difference(time);
  if (diff.inSeconds < 45) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  final y = time.year.toString().padLeft(4, '0');
  final m = twoDigits(time.month);
  final d = twoDigits(time.day);
  return '$y-$m-$d';
}

String formatProfileSummary(
  int? nodes,
  DateTime updatedAt, {
  bool loading = false,
}) {
  final count = nodes == null ? (loading ? '正在加载节点' : '应用后统计') : '$nodes 节点';
  return '$count · ${formatRelativeTime(updatedAt)}';
}

String? formatPerAppSelection(PerAppRules rules) {
  if (rules.mode == 'all') return null;
  final label = rules.mode == 'whitelist' ? '白名单' : '黑名单';
  return '$label · 已选 ${rules.selected.length} 个应用';
}

String formatMihomoVersion(String version, {bool withName = false}) {
  if (version.isEmpty) return 'concord';
  final label = version.startsWith('v') ? version : 'v$version';
  return withName ? 'concord $label' : label;
}

String twoDigits(int n) => n.toString().padLeft(2, '0');

String nowClock() {
  final now = DateTime.now();
  return '${twoDigits(now.hour)}:${twoDigits(now.minute)}:${twoDigits(now.second)}';
}

String protocolLabel(String type) {
  switch (type) {
    case 'Vless':
      return 'VLESS';
    case 'Vmess':
      return 'VMess';
    case 'Shadowsocks':
      return 'SS';
    case 'ShadowsocksR':
      return 'SSR';
    case 'Hysteria2':
      return 'Hysteria2';
    case 'Hysteria':
      return 'Hysteria';
    case 'Socks5':
      return 'SOCKS5';
    case 'Http':
      return 'HTTP';
    case 'Direct':
    case 'Compatible':
    case 'Pass':
      return 'Direct';
    case 'Reject':
    case 'RejectDrop':
      return 'Reject';
    case 'WireGuard':
      return 'WireGuard';
    case 'Selector':
      return '分组';
    case 'URLTest':
      return '自动';
    case 'Fallback':
      return '故障转移';
    case 'LoadBalance':
      return '负载均衡';
    case 'Relay':
      return '链式';
    default:
      return type.isEmpty ? 'Proxy' : type;
  }
}
