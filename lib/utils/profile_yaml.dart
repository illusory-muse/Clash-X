import 'package:yaml/yaml.dart';

({
  int nodeCount,
  bool hasProxyProviders,
  List<String> groupOrder,
  int? mixedPort,
  bool allowLan,
  String? bindAddress,
  bool unifiedDelay,
})
profileSummary(String rawYaml) {
  const empty = (
    nodeCount: 0,
    hasProxyProviders: false,
    groupOrder: <String>[],
    mixedPort: null,
    allowLan: false,
    bindAddress: null,
    unifiedDelay: false,
  );
  try {
    final doc = tryParseYamlMap(rawYaml);
    if (doc == null) return empty;
    final proxies = doc['proxies'];
    final providers = doc['proxy-providers'];
    final groups = doc['proxy-groups'];
    return (
      mixedPort: doc['mixed-port'] is int ? doc['mixed-port'] as int : null,
      allowLan: doc['allow-lan'] == true,
      bindAddress: doc['bind-address'] is String
          ? doc['bind-address'] as String
          : null,
      unifiedDelay: doc['unified-delay'] == true,
      nodeCount: proxies is List ? proxies.length : 0,
      hasProxyProviders: providers is Map && providers.isNotEmpty,
      groupOrder: groups is List
          ? groups
                .whereType<Map>()
                .map((g) => g['name']?.toString() ?? '')
                .where((name) => name.isNotEmpty)
                .toList()
          : const <String>[],
    );
  } on FormatException {
    // Previously stored malformed YAML can still be opened for editing.
    return empty;
  }
}

Map<String, dynamic>? tryParseYamlMap(String source) {
  try {
    final doc = loadYaml(source);
    if (doc == null) return null;
    if (doc is! YamlMap) {
      throw const FormatException('YAML 根节点必须是映射（key: value）');
    }
    return _mapping(doc);
  } on YamlException catch (e) {
    final start = e.span?.start;
    final location = start == null ? '' : '第 ${start.line + 1} 行';
    throw FormatException('YAML $location语法错误：${e.message}');
  }
}

Map<String, dynamic> _mapping(YamlMap input) {
  final out = <String, dynamic>{};
  for (final entry in input.nodes.entries) {
    final key = entry.key;
    if (key is! YamlScalar) throw const FormatException('YAML 键必须是标量');
    final value = _value(entry.value);
    // A bare YAML merge key inherits defaults. Quoted "<<" is ordinary text.
    // Resolve before applying client settings, including controller and TUN fields.
    if (key.value == '<<' && key.style == ScalarStyle.PLAIN) {
      for (final defaults in value is List ? value : [value]) {
        if (defaults is! Map<String, dynamic>) {
          throw const FormatException('YAML 合并键要求映射或映射列表');
        }
        for (final field in defaults.entries) {
          out.putIfAbsent(field.key, () => field.value);
        }
      }
    } else {
      out[key.value.toString()] = value;
    }
  }
  return out;
}

final _binary = RegExp(r'^([+-]?)0[bB]([01]+(?:_[01]+)*)$');

dynamic _value(YamlNode node) {
  if (node is YamlMap) return _mapping(node);
  if (node is YamlList) return node.nodes.map(_value).toList();
  final scalar = node as YamlScalar;
  final value = scalar.value;
  if (value is num && !value.isFinite) {
    throw const FormatException('配置中不能包含非有限数值');
  }
  // Go YAML accepts unquoted binary integers; package:yaml parses them as strings.
  if (value is String && scalar.style == ScalarStyle.PLAIN) {
    final binary = _binary.firstMatch(value);
    if (binary != null) {
      return int.parse(binary[1]! + binary[2]!.replaceAll('_', ''), radix: 2);
    }
  }
  return value;
}
