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
    return _Expansion().value(doc, 0) as Map<String, dynamic>;
  } on StackOverflowError {
    throw const FormatException('YAML 嵌套过深');
  } on YamlException catch (e) {
    final start = e.span?.start;
    final location = start == null ? '' : '第 ${start.line + 1} 行';
    throw FormatException('YAML $location语法错误：${e.message}');
  }
}

// The parser shares nodes referenced by aliases. Expanding into the mutable
// runtime map must count every visit, including inherited mappings and strings.
// A byte limit on the downloaded document alone cannot bound that expansion.
class _Expansion {
  int _nodes = 300000;
  int _characters = 8 << 20;

  void _count(Object? scalar) {
    if (scalar is! String) return;
    _characters -= scalar.length;
    if (_characters < 0) throw const FormatException('YAML 展开后过大');
  }

  dynamic value(YamlNode node, int depth) {
    if (depth > 64 || --_nodes < 0) {
      throw const FormatException('YAML 展开后过大或嵌套过深');
    }
    if (node is YamlMap) return _mapping(node, depth + 1);
    if (node is YamlList) {
      return [for (final item in node.nodes) value(item, depth + 1)];
    }
    final scalar = node as YamlScalar;
    _count(scalar.value);
    return _scalar(scalar);
  }

  Map<String, dynamic> _mapping(YamlMap input, int depth) {
    final out = <String, dynamic>{};
    for (final entry in input.nodes.entries) {
      final key = entry.key;
      if (key is! YamlScalar) throw const FormatException('YAML 键必须是标量');
      _count(key.value);
      final fieldValue = value(entry.value, depth);
      // Resolve bare merge keys before applying client settings. A quoted
      // "<<" is ordinary text and is preserved in the output.
      if (key.value == '<<' && key.style == ScalarStyle.PLAIN) {
        for (final defaults in fieldValue is List ? fieldValue : [fieldValue]) {
          if (defaults is! Map<String, dynamic>) {
            throw const FormatException('YAML 合并键要求映射或映射列表');
          }
          for (final field in defaults.entries) {
            out.putIfAbsent(field.key, () => field.value);
          }
        }
      } else {
        out[key.value.toString()] = fieldValue;
      }
    }
    return out;
  }
}

final _binary = RegExp(r'^([+-]?)0[bB]([01]+(?:_[01]+)*)$');

dynamic _scalar(YamlScalar scalar) {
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
