import 'dart:convert';
import 'dart:typed_data';

import '../utils/profile_yaml.dart' show profileSummary;

class Profile {
  Profile({
    required this.id,
    required this.name,
    required this.rawYaml,
    required this.updatedAt,
    this.url = '',
  });

  final String id;
  final String name;
  final String url;
  final String rawYaml;
  final DateTime updatedAt;

  late final _summary = profileSummary(rawYaml);
  int get nodeCount => _summary.nodeCount;
  bool get hasProxyProviders => _summary.hasProxyProviders;
  List<String> get groupOrder => _summary.groupOrder;
  int? get mixedPort => _summary.mixedPort;
  bool get allowLan => _summary.allowLan;
  String? get bindAddress => _summary.bindAddress;
  bool get unifiedDelay => _summary.unifiedDelay;
  bool get isSubscription => url.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'rawYaml': rawYaml,
    'updatedAt': updatedAt.toIso8601String(),
  };

  static Profile fromJson(Map<String, dynamic> json) {
    if (json
        case {
          'id': String id,
          'name': String name,
          'url': String url,
          'rawYaml': String raw,
          'updatedAt': String timestamp,
        }
        when id.trim().isNotEmpty &&
            name.trim().isNotEmpty &&
            raw.trim().isNotEmpty) {
      final updated = DateTime.tryParse(timestamp);
      if (updated != null) {
        return Profile(
          id: id,
          name: name,
          url: url,
          rawYaml: raw,
          updatedAt: updated,
        );
      }
    }
    throw const FormatException('配置记录格式错误');
  }

  static String encodeList(List<Profile> profiles) => jsonEncode(profiles);

  /// Recovery view of legacy records. A library must also check [recover]'s
  /// damage flag before allowing edits; a partial list is never a clean store.
  static List<Profile> decodeList(String raw) {
    final result = recover(jsonDecode(raw));
    if (result.damaged && result.profiles.isEmpty) {
      throw const FormatException('配置列表损坏');
    }
    return result.profiles;
  }

  static ({List<Profile> profiles, bool damaged}) recover(Object? entries) {
    if (entries is! List) throw const FormatException('配置列表格式错误');
    final profiles = <Profile>[];
    final ids = <String>{};
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) continue;
      try {
        final profile = fromJson(entry);
        if (ids.add(profile.id)) profiles.add(profile);
      } on FormatException {
        // Keep other readable records available for manual recovery.
      }
    }
    return (profiles: profiles, damaged: profiles.length != entries.length);
  }
}

const routingModes = {'rule': '规则', 'global': '全局', 'direct': '直连'};

class AppSettings {
  static const defaultWindowWidth = 1040;
  static const defaultWindowHeight = 720;
  static const minWindowWidth = 860;
  static const minWindowHeight = 580;

  AppSettings({
    this.darkMode = false,
    this.mode = 'rule',
    this.tunEnabled = false,
    this.systemProxyEnabled = false,
    this.proxyEnabled = false,
    this.resumeTunEnabled = false,
    this.resumeSystemProxyEnabled = false,
    this.mixedPort = 7890,
    this.perAppProxy = false,
    this.perAppMode = 'whitelist',
    List<String>? perAppSelected,
    this.windowWidth = defaultWindowWidth,
    this.windowHeight = defaultWindowHeight,
  }) : perAppSelected = perAppSelected ?? [];

  bool darkMode;
  String mode;
  bool tunEnabled;
  bool systemProxyEnabled;
  bool proxyEnabled;
  bool resumeTunEnabled;
  bool resumeSystemProxyEnabled;
  int mixedPort;
  bool perAppProxy;
  String perAppMode;
  List<String> perAppSelected;
  int windowWidth;
  int windowHeight;

  String get effectivePerAppMode => perAppProxy ? perAppMode : 'all';

  Map<String, dynamic> toJson() => {
    'darkMode': darkMode,
    'mode': mode,
    'tunEnabled': tunEnabled,
    'systemProxyEnabled': systemProxyEnabled,
    'proxyEnabled': proxyEnabled,
    'resumeTunEnabled': resumeTunEnabled,
    'resumeSystemProxyEnabled': resumeSystemProxyEnabled,
    'mixedPort': mixedPort,
    'perAppProxy': perAppProxy,
    'perAppMode': perAppMode,
    'perAppSelected': perAppSelected,
    'windowWidth': windowWidth,
    'windowHeight': windowHeight,
  };

  static AppSettings fromJson(Map<String, dynamic> json) {
    final tun = json['tunEnabled'] as bool? ?? false;
    final sys = json['systemProxyEnabled'] as bool? ?? false;
    return AppSettings(
      darkMode: json['darkMode'] as bool? ?? false,
      mode: json['mode'] as String? ?? 'rule',
      tunEnabled: tun,
      systemProxyEnabled: sys,
      proxyEnabled: json['proxyEnabled'] as bool? ?? (tun || sys),
      resumeTunEnabled: json['resumeTunEnabled'] as bool? ?? tun,
      resumeSystemProxyEnabled:
          json['resumeSystemProxyEnabled'] as bool? ?? sys,
      mixedPort: json['mixedPort'] as int? ?? 7890,
      perAppProxy: json['perAppProxy'] as bool? ?? false,
      perAppMode: json['perAppMode'] as String? ?? 'whitelist',
      perAppSelected: (json['perAppSelected'] as List<dynamic>? ?? [])
          .whereType<String>()
          .toList(),
      windowWidth: (json['windowWidth'] as num?)?.toInt() ?? defaultWindowWidth,
      windowHeight:
          (json['windowHeight'] as num?)?.toInt() ?? defaultWindowHeight,
    );
  }
}

class ProxyEntry {
  ProxyEntry({
    required this.name,
    required this.type,
    this.now = '',
    this.all = const [],
    this.delay,
    this.alive = true,
    this.providerName = '',
  });

  final String name;
  final String type;
  final String now;
  final List<String> all;
  final int? delay;
  final bool alive;
  final String providerName;

  ProxyEntry withDelay(int result) => ProxyEntry(
    name: name,
    type: type,
    now: now,
    all: all,
    delay: result,
    alive: result > 0,
    providerName: providerName,
  );

  bool get hasProvider => providerName.isNotEmpty;

  bool get isGroup => groupTypes.contains(type);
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
    required this.nodes,
  });

  final String name;
  final String type;
  final String now;
  final List<ProxyEntry> nodes;

  ProxyGroup withSelection(String selection) =>
      ProxyGroup(name: name, type: type, now: selection, nodes: nodes);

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

/// Outbound type indexed by (provider, node name); local nodes have no provider.
typedef OutboundTypes = Map<(String, String), String>;

enum ConnectionRoute {
  proxy('代理'),
  direct('直连');

  const ConnectionRoute(this.label);
  final String label;
}

class ConnectionItem {
  ConnectionItem({
    required this.id,
    required this.host,
    required this.network,
    required this.chain,
    required this.rule,
    required this.download,
    required this.upload,
    required this.start,
    required this.route,
  });

  final String id;
  final String host;
  final String network;
  final String chain;
  final String rule;
  final int download;
  final int upload;
  final DateTime? start;
  final ConnectionRoute route;

  bool sameAs(ConnectionItem other) =>
      id == other.id &&
      host == other.host &&
      network == other.network &&
      chain == other.chain &&
      rule == other.rule &&
      download == other.download &&
      upload == other.upload &&
      start == other.start &&
      route == other.route;
}

class LogEntry {
  LogEntry({required this.time, required this.level, required this.message});

  final String time;
  final String level;
  final String message;

  late final String _searchText = '$time\n$level\n$message'.toLowerCase();

  bool matches(String query) => query.isEmpty || _searchText.contains(query);
}

class ExitIpInfo {
  const ExitIpInfo({required this.ip, required this.region});

  final String ip;
  final String region;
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

/// The platform confirmed that the native core is no longer running.
class CoreStopped extends CoreException {
  CoreStopped(super.message);
}

/// Startup cannot succeed by retrying the same executable and configuration.
class CoreStartupRejected extends CoreException {
  CoreStartupRejected(super.message);
}

class InstalledApp {
  InstalledApp({required this.name, required this.packageName, this.iconBytes});

  final String name;
  final String packageName;
  final Uint8List? iconBytes;
}
