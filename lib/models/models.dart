import 'dart:convert';

class Profile {
  Profile({
    required this.id,
    required this.name,
    required this.rawYaml,
    required this.updatedAt,
    this.url = '',
    this.overrideYaml = defaultOverrideYaml,
    this.overrideEnabled = true,
  });

  static const String defaultOverrideYaml = '''# 追加配置（更新订阅时自动保留，不会被覆盖）
# 支持用 key+ 追加列表或映射，例如：
# rules+:
#   - DOMAIN-SUFFIX,example.com,DIRECT
#   - IP-CIDR,192.168.3.0/24,DIRECT,no-resolve
''';

  String id;
  String name;
  String url;
  String rawYaml;
  String overrideYaml;
  bool overrideEnabled;
  DateTime updatedAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'rawYaml': rawYaml,
        'overrideYaml': overrideYaml,
        'overrideEnabled': overrideEnabled,
        'updatedAt': updatedAt.toIso8601String(),
      };

  static Profile fromJson(Map<String, dynamic> json) => Profile(
        id: json['id'] as String? ?? 'p_${DateTime.now().millisecondsSinceEpoch}',
        name: json['name'] as String? ?? '未命名',
        url: json['url'] as String? ?? '',
        rawYaml: json['rawYaml'] as String? ?? '',
        overrideYaml: json['overrideYaml'] as String? ?? defaultOverrideYaml,
        overrideEnabled: json['overrideEnabled'] as bool? ?? true,
        updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
            DateTime.now(),
      );

  static String encodeList(List<Profile> profiles) =>
      jsonEncode(profiles.map((p) => p.toJson()).toList());

  static List<Profile> decodeList(String raw) {
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => Profile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }
}

class RemoteBackend {
  RemoteBackend({
    required this.id,
    required this.name,
    required this.url,
    this.secret = '',
  });

  String id;
  String name;
  String url;
  String secret;

  String get normalizedUrl {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.isNotEmpty && !u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    return u;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'secret': secret,
      };

  static RemoteBackend fromJson(Map<String, dynamic> json) => RemoteBackend(
        id: json['id'] as String? ?? 'b_${DateTime.now().millisecondsSinceEpoch}',
        name: json['name'] as String? ?? '后端',
        url: json['url'] as String? ?? '',
        secret: json['secret'] as String? ?? '',
      );
}

class AppSettings {
  AppSettings({
    this.darkMode = false,
    this.mode = 'rule',
    this.tunEnabled = false,
    this.systemProxyEnabled = false,
    this.mixedPort = 7890,
    this.perAppProxy = false,
    this.perAppMode = 'whitelist',
    List<String>? perAppSelected,
    this.activeBackendId = 'local',
    List<RemoteBackend>? backends,
  })  : perAppSelected = perAppSelected ?? [],
        backends = backends ?? [];

  bool darkMode;
  String mode;
  bool tunEnabled;
  bool systemProxyEnabled;
  int mixedPort;
  bool perAppProxy;
  String perAppMode;
  List<String> perAppSelected;
  String activeBackendId;
  List<RemoteBackend> backends;

  String get effectivePerAppMode => perAppProxy ? perAppMode : 'all';

  Map<String, dynamic> toJson() => {
        'darkMode': darkMode,
        'mode': mode,
        'tunEnabled': tunEnabled,
        'systemProxyEnabled': systemProxyEnabled,
        'mixedPort': mixedPort,
        'perAppProxy': perAppProxy,
        'perAppMode': perAppMode,
        'perAppSelected': perAppSelected,
        'activeBackendId': activeBackendId,
        'backends': backends.map((b) => b.toJson()).toList(),
      };

  static AppSettings fromJson(Map<String, dynamic> json) => AppSettings(
        darkMode: json['darkMode'] as bool? ?? false,
        mode: json['mode'] as String? ?? 'rule',
        tunEnabled: json['tunEnabled'] as bool? ?? false,
        systemProxyEnabled: json['systemProxyEnabled'] as bool? ?? false,
        mixedPort: json['mixedPort'] as int? ?? 7890,
        perAppProxy: json['perAppProxy'] as bool? ?? false,
        perAppMode: json['perAppMode'] as String? ?? 'whitelist',
        perAppSelected: (json['perAppSelected'] as List<dynamic>? ?? [])
            .whereType<String>()
            .toList(),
        activeBackendId: json['activeBackendId'] as String? ?? 'local',
        backends: (json['backends'] as List<dynamic>? ?? [])
            .whereType<Map>()
            .map((e) => RemoteBackend.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class ProxyEntry {
  ProxyEntry({
    required this.name,
    required this.type,
    this.now = '',
    this.all = const [],
    this.delay,
    this.alive = true,
    this.history = const [],
  });

  final String name;
  final String type;
  final String now;
  final List<String> all;
  final int? delay;
  final bool alive;
  final List<int> history;

  bool get isGroup => groupTypes.contains(type);

  bool get isSelector => type == 'Selector';
}

const Set<String> groupTypes = {
  'Selector',
  'URLTest',
  'Fallback',
  'LoadBalance',
  'Relay',
};

class ProxyGroup {
  ProxyGroup({
    required this.name,
    required this.type,
    required this.now,
    required this.all,
    required this.nodes,
  });

  final String name;
  final String type;
  final String now;
  final List<String> all;
  final List<ProxyEntry> nodes;

  bool get canSelect => type == 'Selector';

  String get displayType {
    switch (type) {
      case 'Selector':
        return '手动选择';
      case 'URLTest':
        return '自动测速';
      case 'Fallback':
        return '故障转移';
      case 'LoadBalance':
        return '负载均衡';
      case 'Relay':
        return '链式代理';
      default:
        return type;
    }
  }
}

class ConnectionItem {
  ConnectionItem({
    required this.id,
    required this.host,
    required this.network,
    required this.process,
    required this.chain,
    required this.rule,
    required this.download,
    required this.upload,
    required this.start,
    required this.isProxy,
  });

  final String id;
  final String host;
  final String network;
  final String process;
  final String chain;
  final String rule;
  final int download;
  final int upload;
  final DateTime? start;
  final bool isProxy;
}

class LogEntry {
  LogEntry({required this.time, required this.level, required this.message});

  final String time;
  final String level;
  final String message;
}

class ExitIpInfo {
  ExitIpInfo({
    required this.ip,
    required this.region,
    this.country = '',
    this.countryCode = '',
    this.city = '',
  });

  final String ip;
  final String region;
  final String country;
  final String countryCode;
  final String city;
}

class ExitIpException implements Exception {
  ExitIpException(this.message);
  final String message;
  @override
  String toString() => message;
}

class CoreException implements Exception {
  CoreException(this.message);
  final String message;
  @override
  String toString() => message;
}

class InstalledApp {
  InstalledApp({required this.name, required this.packageName});

  final String name;
  final String packageName;
}
