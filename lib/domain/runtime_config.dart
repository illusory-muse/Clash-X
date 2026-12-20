import 'package:yaml/yaml.dart';
import 'package:yaml_writer/yaml_writer.dart';

import '../models/models.dart';
import '../utils/format.dart';

Map<String, dynamic> _deepCopyMap(Map<dynamic, dynamic> input) {
  final out = <String, dynamic>{};
  input.forEach((key, value) {
    out[key.toString()] = _deepCopy(value);
  });
  return out;
}

dynamic _deepCopy(dynamic value) {
  if (value is Map) return _deepCopyMap(value);
  if (value is List) return value.map(_deepCopy).toList();
  return value;
}

bool _deepEquals(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_deepEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

String? _namedItemKey(dynamic item) {
  if (item is Map && item['name'] != null) {
    final name = item['name'].toString().trim();
    if (name.isNotEmpty) return 'name:$name';
  }
  return null;
}

/// Merges lists with override entries first. Duplicate entries (same `name`
/// for proxies/groups/providers, or deep-equal scalar/rule entries) from the
/// original config are dropped so the override wins.
List<dynamic> _mergeListPreferOverride(
  List<dynamic> base,
  List<dynamic> override,
) {
  final result = <dynamic>[];
  final nameIndex = <String, int>{};
  final unnamedIncoming = <dynamic>[];
  for (final raw in override) {
    final item = _deepCopy(raw);
    final key = _namedItemKey(item);
    if (key != null) {
      final existing = nameIndex[key];
      if (existing != null) {
        result[existing] = item;
      } else {
        nameIndex[key] = result.length;
        result.add(item);
      }
    } else {
      unnamedIncoming.add(item);
      result.add(item);
    }
  }
  for (final baseItem in base) {
    final key = _namedItemKey(baseItem);
    if (key != null) {
      if (nameIndex.containsKey(key)) continue;
    } else if (unnamedIncoming.any((e) => _deepEquals(e, baseItem))) {
      continue;
    }
    result.add(_deepCopy(baseItem));
  }
  return result;
}

/// Recursively merges maps with override entries first and override values
/// taking priority whenever the same key exists in the original config.
Map<String, dynamic> _mergeMapPreferOverride(
  Map<String, dynamic> base,
  Map<String, dynamic> override,
) {
  final result = <String, dynamic>{};
  override.forEach((rawKey, value) {
    final key = rawKey.toString();
    if (key.endsWith('+')) {
      final target = key.substring(0, key.length - 1);
      final baseTarget = base[target];
      if (value is List) {
        final baseList = baseTarget is List
            ? List<dynamic>.from(baseTarget)
            : <dynamic>[];
        result[target] = _mergeListPreferOverride(
          baseList,
          List<dynamic>.from(value),
        );
      } else if (value is Map) {
        final baseMap = baseTarget is Map
            ? _deepCopyMap(baseTarget)
            : <String, dynamic>{};
        result[target] = _mergeMapPreferOverride(baseMap, _deepCopyMap(value));
      } else {
        result[target] = _deepCopy(value);
      }
      return;
    }
    final baseValue = base[key];
    if (value is Map && baseValue is Map) {
      result[key] = _mergeMapPreferOverride(
        _deepCopyMap(baseValue),
        _deepCopyMap(value),
      );
    } else {
      result[key] = _deepCopy(value);
    }
  });
  base.forEach((rawKey, value) {
    final key = rawKey.toString();
    if (result.containsKey(key)) return;
    result[key] = _deepCopy(value);
  });
  return result;
}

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

/// Builds the final Mihomo runtime configuration from the active profile,
/// the user's override fragment and Clash-X runtime settings.
String buildRuntimeConfig({
  required Profile? profile,
  required AppSettings settings,
  required bool isAndroid,
  int? mixedPort,
}) {
  Map<String, dynamic> merged;
  if (profile == null) {
    // Built-in empty config so the core daemon can always run even before the
    // user adds a profile.
    merged = <String, dynamic>{
      'rules': ['MATCH,DIRECT'],
    };
  } else {
    if (profile.rawYaml.trim().isEmpty) {
      throw const FormatException('配置文件内容为空');
    }
    final base = tryParseYamlMap(profile.rawYaml);
    if (base == null) {
      throw const FormatException('配置文件内容为空');
    }
    merged = _deepCopyMap(base);

    if (profile.overrideYaml.trim().isNotEmpty) {
      try {
        final override = tryParseYamlMap(profile.overrideYaml);
        if (override != null) {
          merged = _mergeMapPreferOverride(merged, override);
        }
      } on FormatException catch (e) {
        throw FormatException('覆写配置解析失败：${e.message}');
      } on Exception catch (e) {
        throw FormatException('覆写配置解析失败：$e');
      }
    }
  }

  merged['mode'] = settings.mode;
  final port = mixedPort ?? settings.mixedPort;
  merged['mixed-port'] = port;
  // Mihomo opens the individual inbound listeners before the mixed listener.
  for (final key in ['port', 'socks-port', 'redir-port', 'tproxy-port']) {
    if (merged[key] == port) merged.remove(key);
  }
  merged['log-level'] = 'info';
  merged.putIfAbsent('allow-lan', () => false);
  merged.putIfAbsent('ipv6', () => false);
  merged.putIfAbsent('unified-delay', () => true);

  if (isAndroid) {
    // Local mode and VPN reuse this file. Prepare DNS before the native
    // session enables TUN, or its DNS hijack has no resolver to forward to.
    final dns = _defaultTunDns();
    final existingDns = merged['dns'];
    if (existingDns is Map) {
      dns.addAll(_deepCopyMap(existingDns));
    }
    dns['enable'] = true;
    // Keep the TUN address derived by mihomo deterministic and aligned with
    // the Android VpnService address 198.18.0.1/30 + DNS 198.18.0.2.
    dns['enhanced-mode'] = 'fake-ip';
    dns['fake-ip-range'] = '198.18.0.1/16';
    merged['dns'] = dns;
    // A TUN descriptor belongs to one native start, not the saved YAML.
    merged['tun'] = {'enable': false};
  } else if (settings.tunEnabled) {
    merged['tun'] = {
      'enable': true,
      'stack': 'mixed',
      'auto-route': true,
      'auto-detect-interface': true,
      'dns-hijack': ['any:53'],
    };
    merged.putIfAbsent('dns', _defaultTunDns);
  } else {
    final existing = merged['tun'];
    if (existing is Map) {
      final tun = _deepCopyMap(existing);
      tun['enable'] = false;
      merged['tun'] = tun;
    } else {
      merged['tun'] = {'enable': false};
    }
  }

  return YamlWriter(allowUnquotedStrings: true).write(merged);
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

/// Validates a user-edited YAML fragment and returns an error message or null.
String? validateYamlFragment(String source, {bool allowEmpty = false}) {
  if (source.trim().isEmpty) {
    return allowEmpty ? null : '配置内容不能为空';
  }
  try {
    final map = tryParseYamlMap(source);
    if (map == null) return allowEmpty ? null : '配置内容不能为空';
    return null;
  } on FormatException catch (e) {
    return e.message;
  } on Exception catch (e) {
    return 'YAML 语法错误：$e';
  }
}
