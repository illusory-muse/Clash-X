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

void _mergeOverride(Map<String, dynamic> base, Map<String, dynamic> override) {
  override.forEach((key, value) {
    if (key.endsWith('+')) {
      final target = key.substring(0, key.length - 1);
      if (value is List) {
        final current = base[target] is List
            ? List<dynamic>.from(base[target] as List)
            : <dynamic>[];
        final incoming = value.map(_deepCopy).toList();
        base[target] = target == 'rules'
            ? [...incoming, ...current]
            : [...current, ...incoming];
      } else if (value is Map) {
        final current = base[target] is Map
            ? _deepCopyMap(base[target] as Map)
            : <String, dynamic>{};
        value.forEach((k, v) {
          current[k.toString()] = _deepCopy(v);
        });
        base[target] = current;
      } else {
        base[target] = _deepCopy(value);
      }
      return;
    }
    if (value is Map && base[key] is Map) {
      final copy = _deepCopyMap(base[key] as Map);
      _mergeOverride(copy, _deepCopyMap(value));
      base[key] = copy;
    } else {
      base[key] = _deepCopy(value);
    }
  });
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
  int androidFd = 0,
}) {
  final Map<String, dynamic> merged;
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

    if (profile.overrideEnabled && profile.overrideYaml.trim().isNotEmpty) {
      try {
        final override = tryParseYamlMap(profile.overrideYaml);
        if (override != null) _mergeOverride(merged, override);
      } on FormatException catch (e) {
        throw FormatException('追加配置解析失败：${e.message}');
      } on Exception catch (e) {
        throw FormatException('追加配置解析失败：$e');
      }
    }
  }

  merged['mode'] = settings.mode;
  merged['mixed-port'] = settings.mixedPort;
  merged['log-level'] = 'info';
  merged.putIfAbsent('allow-lan', () => false);
  merged.putIfAbsent('ipv6', () => false);
  merged.putIfAbsent('unified-delay', () => true);

  if (isAndroid) {
    final vpnOn = androidFd > 0;
    if (vpnOn) {
      merged['tun'] = {
        'enable': true,
        'stack': 'mixed',
        'auto-route': false,
        'auto-detect-interface': false,
        'dns-hijack': ['any:53'],
        'file-descriptor': androidFd,
      };
      merged.putIfAbsent('dns', _defaultTunDns);
    } else {
      merged['tun'] = {'enable': false};
    }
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
