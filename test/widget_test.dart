import 'package:clashx/models/models.dart';
import 'package:clashx/domain/runtime_config.dart';
import 'package:clashx/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('builds runtime config with override and runtime settings', () {
    final profile = Profile(
      id: 'p1',
      name: 'Test',
      rawYaml: '''
mode: rule
proxies:
  - { name: HK, type: trojan, server: example.com, port: 443, password: x }
proxy-groups:
  - { name: Proxy, type: select, proxies: [HK, DIRECT] }
rules:
  - MATCH,Proxy
''',
      overrideYaml: '''
rules+:
  - DOMAIN-SUFFIX,local,DIRECT
dns:
  enable: true
  nameserver: [1.1.1.1]
''',
      updatedAt: DateTime(2026, 1, 1),
    );
    final settings = AppSettings(mode: 'global', mixedPort: 7899);
    final yaml = buildRuntimeConfig(
      profile: profile,
      settings: settings,
      isAndroid: false,
    );
    expect(yaml, contains('mode: global'));
    expect(yaml, contains('mixed-port: 7899'));
    expect(yaml, contains('DOMAIN-SUFFIX,local,DIRECT'));
    expect(yaml, isNot(contains('file-descriptor')));
    expect(yaml, contains('MATCH,Proxy'));
  });

  test('only listeners colliding with the managed port are removed', () {
    final profile = Profile(
      id: 'listen',
      name: 'listen',
      updatedAt: DateTime(2026),
      rawYaml: 'port: 7890\nsocks-port: 7891\nredir-port: 7892\nrules: []',
      overrideYaml: 'tproxy-port: 7890\nredir-port: 7890',
    );
    Map<String, dynamic> runtime(int port) => tryParseYamlMap(
      buildRuntimeConfig(
        profile: profile,
        settings: AppSettings(),
        isAndroid: false,
        mixedPort: port,
      ),
    )!;
    final standard = runtime(7890);
    expect(standard['mixed-port'], 7890);
    expect(standard['socks-port'], 7891);
    for (final field in ['port', 'redir-port', 'tproxy-port']) {
      expect(standard.containsKey(field), isFalse);
      expect(runtime(7891)[field], 7890);
    }
    expect(runtime(7891).containsKey('socks-port'), isFalse);
  });

  test('Android mode writes only replace the top-level scalar', () {
    const raw =
        'name: 场景\nsub: {mode: global}\nmode: rule # mode\nentry: "001"\n';
    expect(runtimeWithMode(raw, 'direct'), raw.replaceFirst('rule', 'direct'));
    for (final invalid in ['', 'null', '# empty', 'mode: []', 'rules: []']) {
      expect(() => runtimeWithMode(invalid, 'rule'), throwsFormatException);
    }
  });

  test('android local-only runtime still prepares DNS for later VPN mode', () {
    final yaml = buildRuntimeConfig(
      profile: null,
      settings: AppSettings(),
      isAndroid: true,
    );
    final map = tryParseYamlMap(yaml)!;
    final tun = map['tun'] as Map;
    expect(tun['enable'], isFalse);
    expect(tun.containsKey('file-descriptor'), isFalse);
    final dns = map['dns'] as Map;
    expect(dns['enable'], isTrue);
    expect(dns['nameserver'], isNotEmpty);
    expect(dns['enhanced-mode'], 'fake-ip');
    expect(dns['fake-ip-range'], '198.18.0.1/16');
  });

  test('android runtime forces DNS on even if the profile disabled it', () {
    final profile = Profile(
      id: 'p_dns',
      name: 'NoDns',
      rawYaml: """
mode: rule
dns:
  enable: false
  nameserver: [223.5.5.5]
rules:
  - MATCH,DIRECT
""",
      updatedAt: DateTime(2026, 1, 1),
    );
    final yaml = buildRuntimeConfig(
      profile: profile,
      settings: AppSettings(),
      isAndroid: true,
    );
    final dns = (tryParseYamlMap(yaml)!['dns'] as Map);
    expect(dns['enable'], isTrue);
    expect(dns['nameserver'], ['223.5.5.5']);
    expect(dns['default-nameserver'], isNotEmpty);
  });

  test('override entries come first and win over original duplicates', () {
    final profile = Profile(
      id: 'p_order',
      name: 'Order',
      rawYaml: """
mode: rule
proxies:
  - { name: A, type: vmess, server: old.example.com, port: 1, uuid: old, alterId: 0 }
  - { name: B, type: vmess, server: b.example.com, port: 2, uuid: b, alterId: 0 }
proxy-groups:
  - { name: G, type: select, proxies: [A, B] }
  - { name: H, type: select, proxies: [B] }
rules:
  - DOMAIN-SUFFIX,example.com,DIRECT
  - DOMAIN,same.com,DIRECT
  - MATCH,DIRECT
dns:
  enable: false
  fallback: [8.8.8.8]
  nameserver: [9.9.9.9]
""",
      overrideYaml: """
rules+:
  - DOMAIN,dup.com,REJECT
  - DOMAIN,same.com,DIRECT
  - DOMAIN,new.com,DIRECT
proxies+:
  - { name: A, type: vmess, server: new.example.com, port: 3, uuid: new, alterId: 0 }
  - { name: C, type: vmess, server: c.example.com, port: 4, uuid: c, alterId: 0 }
proxy-groups+:
  - { name: G, type: select, proxies: [C, A] }
dns:
  enable: true
  nameserver: [1.1.1.1]
""",
      updatedAt: DateTime(2026, 1, 1),
    );
    final yaml = buildRuntimeConfig(
      profile: profile,
      settings: AppSettings(),
      isAndroid: false,
    );
    final map = tryParseYamlMap(yaml)!;
    final proxies = (map['proxies'] as List).cast<Map>();
    expect(proxies.map((p) => p['name']).toList(), ['A', 'C', 'B']);
    expect(proxies.first['server'], 'new.example.com');
    final groups = (map['proxy-groups'] as List).cast<Map>();
    expect(groups.map((g) => g['name']).toList(), ['G', 'H']);
    expect((groups.first['proxies'] as List), ['C', 'A']);
    final rules = (map['rules'] as List).cast<String>();
    expect(rules, [
      'DOMAIN,dup.com,REJECT',
      'DOMAIN,same.com,DIRECT',
      'DOMAIN,new.com,DIRECT',
      'DOMAIN-SUFFIX,example.com,DIRECT',
      'MATCH,DIRECT',
    ]);
    final dns = map['dns'] as Map;
    expect(dns['enable'], isTrue);
    expect(dns['nameserver'], ['1.1.1.1']);
    expect(dns['fallback'], ['8.8.8.8']);
  });

  test(
    'Android runtime never persists a previous or imported TUN descriptor',
    () {
      final profile = Profile(
        id: 'p2',
        name: 'Starter',
        rawYaml:
            'tun: {enable: true, file-descriptor: 42}\nrules: ["MATCH,DIRECT"]',
        updatedAt: DateTime(2026, 1, 1),
      );
      final yaml = buildRuntimeConfig(
        profile: profile,
        settings: AppSettings(),
        isAndroid: true,
      );
      expect(tryParseYamlMap(yaml)!['tun'], {'enable': false});
      expect(yaml, isNot(contains('file-descriptor')));
    },
  );

  test('empty runtime config starts core without a profile', () {
    final yaml = buildRuntimeConfig(
      profile: null,
      settings: AppSettings(),
      isAndroid: false,
    );
    expect(yaml, contains('MATCH,DIRECT'));
    expect(yaml, isNot(contains('proxies:')));
    expect(yaml, contains('tun'));
    expect(yaml, contains('enable: false'));
  });

  test(
    'override config is always retained, including legacy disabled profiles',
    () {
      final profile = Profile.fromJson({
        'id': 'legacy',
        'name': 'Legacy',
        'rawYaml': 'rules:\n  - MATCH,DIRECT\n',
        'overrideYaml': 'rules+:\n  - DOMAIN,override.example,DIRECT\n',
        'overrideEnabled': false,
        'updatedAt': '2026-01-01T00:00:00.000',
      });
      final yaml = buildRuntimeConfig(
        profile: profile,
        settings: AppSettings(),
        isAndroid: false,
      );
      final rules = (tryParseYamlMap(yaml)!['rules'] as List).cast<String>();
      expect(rules.first, 'DOMAIN,override.example,DIRECT');
    },
  );

  test('settings keep master proxy state and migrate old settings', () {
    final migrated = AppSettings.fromJson({
      'tunEnabled': true,
      'systemProxyEnabled': false,
    });
    expect(migrated.proxyEnabled, isTrue);
    expect(migrated.resumeTunEnabled, isTrue);
    final round = AppSettings.fromJson({
      'tunEnabled': false,
      'systemProxyEnabled': false,
      'proxyEnabled': false,
      'resumeTunEnabled': true,
      'resumeSystemProxyEnabled': true,
    });
    expect(round.proxyEnabled, isFalse);
    expect(round.resumeTunEnabled, isTrue);
    expect(round.resumeSystemProxyEnabled, isTrue);
    final sized = AppSettings.fromJson({
      'windowWidth': 1280,
      'windowHeight': 800,
    });
    expect(sized.windowWidth, 1280);
    expect(sized.windowHeight, 800);
    expect(sized.toJson()['windowWidth'], 1280);
  });
}
