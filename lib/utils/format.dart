import 'package:yaml/yaml.dart';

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

const String starterRawYaml = '''# Clash-X 内置配置
# 可在「配置」页添加订阅，或直接编辑此文件
mode: rule
proxy-groups:
  - name: 默认代理
    type: select
    proxies:
      - DIRECT
rules:
  - DOMAIN-SUFFIX,local,DIRECT
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - MATCH,DIRECT
''';

String formatUptime(int seconds) {
  final h = (seconds ~/ 3600).toString().padLeft(2, '0');
  final m = ((seconds % 3600) ~/ 60).toString().padLeft(2, '0');
  final s = (seconds % 60).toString().padLeft(2, '0');
  return '$h:$m:$s';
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

String formatRelativeTime(DateTime time) {
  final diff = DateTime.now().difference(time);
  if (diff.inSeconds < 45) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  final y = time.year.toString().padLeft(4, '0');
  final m = time.month.toString().padLeft(2, '0');
  final d = time.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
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

String regionTag(String name) {
  final upper = name.toUpperCase();
  final lower = name.toLowerCase();
  bool has(List<String> keys) => keys.any((k) => lower.contains(k));
  if (upper == 'DIRECT' || has(['direct', '直连'])) return 'DIR';
  if (upper == 'REJECT' || has(['reject', '拒绝'])) return 'REJ';
  if (has(['香港', 'hong kong', 'hongkong', '🇭🇰']) || RegExp(r'(^|[^a-z])hk([^a-z]|$)').hasMatch(lower)) return 'HK';
  if (has(['台湾', '台北', 'taiwan', 'taipei', '🇹🇼']) || RegExp(r'(^|[^a-z])tw([^a-z]|$)').hasMatch(lower)) return 'TW';
  if (has(['日本', '东京', '大阪', 'japan', 'tokyo', 'osaka', '🇯🇵']) || RegExp(r'(^|[^a-z])jp([^a-z]|$)').hasMatch(lower)) return 'JP';
  if (has(['新加坡', '狮城', 'singapore', '🇸🇬']) || RegExp(r'(^|[^a-z])sg([^a-z]|$)').hasMatch(lower)) return 'SG';
  if (has(['美国', '洛杉矶', '圣何塞', '西雅图', '纽约', 'united states', 'los angeles', 'san jose', 'seattle', '🇺🇸']) || RegExp(r'(^|[^a-z])(us|usa)([^a-z]|$)').hasMatch(lower)) return 'US';
  if (has(['英国', '伦敦', 'united kingdom', 'london', '🇬🇧']) || RegExp(r'(^|[^a-z])(uk|gb)([^a-z]|$)').hasMatch(lower)) return 'UK';
  if (has(['德国', '法兰克福', 'germany', 'frankfurt', '🇩🇪']) || RegExp(r'(^|[^a-z])de([^a-z]|$)').hasMatch(lower)) return 'DE';
  if (has(['韩国', '首尔', 'korea', 'seoul', '🇰🇷']) || RegExp(r'(^|[^a-z])kr([^a-z]|$)').hasMatch(lower)) return 'KR';
  if (has(['加拿大', 'canada', '🇨🇦']) || RegExp(r'(^|[^a-z])ca([^a-z]|$)').hasMatch(lower)) return 'CA';
  if (has(['澳大利亚', '澳洲', 'australia', '🇦🇺']) || RegExp(r'(^|[^a-z])au([^a-z]|$)').hasMatch(lower)) return 'AU';
  if (has(['法国', 'france', '🇫🇷']) || RegExp(r'(^|[^a-z])fr([^a-z]|$)').hasMatch(lower)) return 'FR';
  if (has(['荷兰', 'netherlands', '🇳🇱']) || RegExp(r'(^|[^a-z])nl([^a-z]|$)').hasMatch(lower)) return 'NL';
  if (has(['俄罗斯', 'russia', '🇷🇺']) || RegExp(r'(^|[^a-z])ru([^a-z]|$)').hasMatch(lower)) return 'RU';
  if (has(['土耳其', 'turkey', '🇹🇷']) || RegExp(r'(^|[^a-z])tr([^a-z]|$)').hasMatch(lower)) return 'TR';
  if (has(['印度', 'india', '🇮🇳']) || RegExp(r'(^|[^a-z])in([^a-z]|$)').hasMatch(lower)) return 'IN';
  if (has(['局域网', '内网', 'lan', 'local', '内网ip'])) return 'LAN';
  final cleaned = name.replaceAll(RegExp(r'[^A-Za-z]'), '');
  if (cleaned.length >= 2) return cleaned.substring(0, 2).toUpperCase();
  return '节点';
}

int countProxyNodes(String rawYaml) {
  try {
    final doc = loadYaml(rawYaml);
    if (doc is Map) {
      final proxies = doc['proxies'];
      if (proxies is List) return proxies.length;
      final providers = doc['proxy-providers'];
      if (providers is Map) return providers.length;
    }
  } catch (_) {
    // Invalid YAML is reported by the editor on save.
  }
  return 0;
}

Map<String, dynamic>? tryParseYamlMap(String source) {
  final doc = loadYaml(source);
  if (doc == null) return null;
  if (doc is Map) return _deepConvertMap(doc);
  throw const FormatException('YAML 根节点必须是映射（key: value）');
}

Map<String, dynamic> _deepConvertMap(Map<dynamic, dynamic> input) {
  final out = <String, dynamic>{};
  input.forEach((key, value) {
    out[key.toString()] = _deepConvert(value);
  });
  return out;
}

dynamic _deepConvert(dynamic value) {
  if (value is Map) return _deepConvertMap(value);
  if (value is List) return value.map(_deepConvert).toList();
  return value;
}

String capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
