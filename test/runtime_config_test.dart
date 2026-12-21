import 'package:clashx/models/models.dart';
import 'package:clashx/domain/runtime_config.dart';
import 'package:clashx/domain/runtime_yaml.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('keeps the original routing rules and applies runtime settings', () {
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
    expect(tryParseYamlMap(yaml)!['rules'], ['MATCH,Proxy']);
    expect(yaml, isNot(contains('file-descriptor')));
    expect(yaml, contains('MATCH,Proxy'));
  });

  test(
    'preserves quoted strings and special map keys through runtime YAML',
    () {
      const raw = '''
proxies:
  - name: 'TRUE'
    type: trojan
    server: example.test
    port: 443
    password: '!demo'
    ws-opts:
      headers: { 'X-Test': '0x12' }
dns:
  nameserver-policy:
    '+.example.test': '223.5.5.5'
    '*.example.org': '119.29.29.29'
rules: ['MATCH,TRUE']
''';
      final profile = Profile(
        id: 'test',
        name: 'Test',
        rawYaml: raw,
        updatedAt: DateTime(2026),
      );
      final yaml = buildRuntimeConfig(
        profile: profile,
        settings: AppSettings(),
        isAndroid: false,
      );
      final source = tryParseYamlMap(raw)!;
      final config = tryParseYamlMap(yaml)!;
      expect(config['proxies'], source['proxies']);
      expect(config['dns'], source['dns']);
    },
  );

  test('CIDRs and literal backslashes survive both YAML parsers', () {
    final values = <String, dynamic>{
      'rules': ['IP-CIDR,10.0.0.0/8,DIRECT,no-resolve'],
      'provider': {
        '*.example.test': r'\/path/\w+',
        'a: b': 'https://example.test/file?p=a,b',
        'quote': '"demo"\r\n...\n',
        'name': '中文 🚀',
        '': null,
      },
      'nested': [
        [{}, [], true, false, null, 2, 3.14],
        {
          'nested': [1, 2],
        },
      ],
      'literals': [
        'TRUE',
        '0x12',
        'null',
        'yes',
        '01',
        '1.0',
        '---',
        '*',
        '!',
        r'\/',
        'a\u0085b\u2028c\u2029d',
        'a\u007fb\u009fc\ufffe\uffff',
      ],
    };
    final yaml = encodeRuntimeYaml(values);
    expect(yaml, contains('10.0.0.0/8'));
    expect(tryParseYamlMap(yaml), values);
    expect(
      () => encodeRuntimeYaml({'delay': double.infinity}),
      throwsFormatException,
    );
  });

  test(
    'resolves YAML aliases before client settings without changing quoted keys',
    () {
      const raw = '''
<<: {external-controller: localhost:9999, secret: hidden, mixed-port: 7999}
tun:
  <<: {enable: true, file-descriptor: 42}
base: &base {type: http, server: first.test, port: 1001}
proxies:
  - name: sample
    server: explicit.test
    <<: [*base, {type: socks5, port: 2020, udp: true}]
    port: 3003
literal: {'<<': value}
rules: ['MATCH,DIRECT']
''';
      final profile = Profile(
        id: 'p',
        name: 'test',
        rawYaml: raw,
        updatedAt: DateTime(2026),
      );
      final yaml = buildRuntimeConfig(
        profile: profile,
        settings: AppSettings(),
        isAndroid: false,
      );
      expect(yaml, isNot(contains('hidden')));
      expect(yaml, isNot(contains('external-controller')));
      expect(yaml, isNot(contains('file-descriptor')));
      final doc = tryParseYamlMap(yaml)!;
      expect(doc['mixed-port'], 7999);
      expect(doc['tun'], {'enable': false});
      expect(doc['literal'], {'<<': 'value'});
      expect(doc['proxies'], [
        {
          'name': 'sample',
          'server': 'explicit.test',
          'type': 'http',
          'port': 3003,
          'udp': true,
        },
      ]);
      expect(() => tryParseYamlMap('<<: invalid'), throwsFormatException);
    },
  );

  test(
    'profile mixed-port leads unless the runtime explicitly assigns one',
    () {
      Profile profile(String yaml) => Profile(
        id: 'port',
        name: 'Port',
        rawYaml: yaml,
        updatedAt: DateTime(2026),
      );
      for (final invalid in [
        'mixed-port: 0',
        'mixed-port: -1',
        'mixed-port: 70000',
        "mixed-port: '3456'",
        'mixed-port: 3456.5',
        'mixed-port: .inf',
        'mixed-port: [3456]',
      ]) {
        expect(
          runtimeMixedPort(profile('$invalid\nrules: []')),
          isNull,
          reason: invalid,
        );
      }
      expect(runtimeMixedPort(null), isNull);
      expect(runtimeMixedPort(profile('rules: []')), isNull);
      final rest = tryParseYamlMap(
        buildRuntimeConfig(
          profile: null,
          settings: AppSettings(),
          isAndroid: false,
        ),
      )!;
      expect(rest['mixed-port'], 7890);
      expect(rest['unified-delay'], isFalse);
      expect(rest['allow-lan'], isFalse);
      expect(rest['ipv6'], isFalse);
      expect(rest['log-level'], 'info');
      expect(rest.containsKey('find-process-mode'), isFalse);

      const raw = '''
mixed-port: 3456
port: 3456
socks-port: 3456
redir-port: 7890
rules: ['MATCH,DIRECT']
''';
      final source = profile(raw);
      expect(runtimeMixedPort(source), 3456);
      final settings = AppSettings(mixedPort: 7890);
      Map<String, dynamic> runtime(int? override) => tryParseYamlMap(
        buildRuntimeConfig(
          profile: source,
          settings: settings,
          isAndroid: false,
          mixedPort: override,
        ),
      )!;
      final preferred = runtime(null);
      expect(preferred['mixed-port'], 3456);
      expect(preferred.containsKey('port'), isFalse);
      expect(preferred.containsKey('socks-port'), isFalse);
      expect(preferred['redir-port'], 7890);
      final explicit = runtime(7777);
      expect(explicit['mixed-port'], 7777);
      expect(explicit['port'], 3456);
      expect(explicit['socks-port'], 3456);
      expect(explicit['redir-port'], 7890);
      expect(settings.mixedPort, 7890);
      expect(source.rawYaml, raw);
    },
  );

  test('runtime defaults never override explicit profile policy fields', () {
    Profile profile(String raw) => Profile(
      id: 'policy',
      name: 'Policy',
      rawYaml: raw,
      updatedAt: DateTime(2026),
    );
    for (final value in ['true', 'false']) {
      final runtime = tryParseYamlMap(
        buildRuntimeConfig(
          profile: profile('''
mode: direct
unified-delay: $value
ipv6: $value
allow-lan: $value
log-level: warning
find-process-mode: strict
rules: ['MATCH,DIRECT']
'''),
          settings: AppSettings(mode: 'rule'),
          isAndroid: false,
        ),
      )!;
      expect(runtime['mode'], 'rule');
      expect(runtime['unified-delay'], value == 'true');
      expect(runtime['ipv6'], value == 'true');
      expect(runtime['allow-lan'], value == 'true');
      expect(runtime['log-level'], 'warning');
      expect(runtime['find-process-mode'], 'strict');
    }
    for (final raw in [
      'unified-delay: true\nrules: []',
      'unified-delay: false\nrules: []',
      'rules: []',
      'unified-delay: true\nrules: [',
      'unified-delay: true\n',
      '<<: [invalid]',
    ]) {
      var expected = false;
      try {
        expected = tryParseYamlMap(raw)?['unified-delay'] == true;
      } on FormatException {
        expected = false;
      }
      expect(runtimeUnifiedDelay(profile(raw)), expected, reason: raw);
    }
    expect(runtimeUnifiedDelay(null), isFalse);
    expect(runtimeUnifiedDelay(profile('unified-delay: true\n')), isTrue);
  });

  test(
    'desktop TUN and DNS defaults merge beneath explicit profile values',
    () {
      final source = Profile(
        id: 'tun_dns',
        name: 'TUN DNS',
        updatedAt: DateTime(2026),
        rawYaml: '''
tun:
  enable: false
  stack: gvisor
  auto-route: false
  auto-detect-interface: false
  dns-hijack: ['198.18.0.2:53']
  mtu: 1400
  file-descriptor: 42
dns:
  enable: false
  ipv6: true
  enhanced-mode: redir-host
  nameserver: ['1.1.1.1']
  fake-ip-filter: ['+.lan']
rules: ['MATCH,DIRECT']
''',
      );
      final config = tryParseYamlMap(
        buildRuntimeConfig(
          profile: source,
          settings: AppSettings(tunEnabled: true),
          isAndroid: false,
        ),
      )!;
      final tun = config['tun'] as Map<String, dynamic>;
      expect(tun['enable'], isTrue);
      expect(tun['stack'], 'gvisor');
      expect(tun['auto-route'], isFalse);
      expect(tun['auto-detect-interface'], isFalse);
      expect(tun['dns-hijack'], ['198.18.0.2:53']);
      expect(tun['mtu'], 1400);
      expect(tun.containsKey('file-descriptor'), isFalse);
      final dns = config['dns'] as Map<String, dynamic>;
      expect(dns['enable'], isFalse);
      expect(dns['ipv6'], isTrue);
      expect(dns['enhanced-mode'], 'redir-host');
      expect(dns['nameserver'], ['1.1.1.1']);
      expect(dns['fake-ip-filter'], ['+.lan']);
      expect(dns['default-nameserver'], isNotEmpty);
      expect(dns['fake-ip-range'], '198.18.0.1/16');
      final partial = tryParseYamlMap(
        buildRuntimeConfig(
          profile: Profile(
            id: 'partial',
            name: 'Partial',
            rawYaml: 'tun: {mtu: 1380}\nrules: []',
            updatedAt: DateTime(2026),
          ),
          settings: AppSettings(tunEnabled: true),
          isAndroid: false,
        ),
      )!;
      final merged = partial['tun'] as Map<String, dynamic>;
      expect(merged['enable'], isTrue);
      expect(merged['mtu'], 1380);
      expect(merged['stack'], 'mixed');
      expect(merged['auto-route'], isTrue);
      expect(merged['auto-detect-interface'], isTrue);
      expect(merged['dns-hijack'], ['any:53']);
      expect((partial['dns'] as Map)['enhanced-mode'], 'fake-ip');
      expect(source.rawYaml, contains('file-descriptor: 42'));
    },
  );

  test('validate and apply agree on unsupported YAML and binary integers', () {
    for (final source in [
      '<<: 42',
      '? [key, value]\n: value',
      'proxy: {delay: .inf}',
      'delays: [.nan]',
      'rules: [',
    ]) {
      expect(validateProfileYaml(source), isNotNull, reason: source);
      expect(() => tryParseYamlMap(source), throwsFormatException);
    }
    const raw = "routing-mark: 0b1010\nvalues: ['0b1010', 0b10_11, -0b11]";
    expect(validateProfileYaml(raw), isNull);
    final config = tryParseYamlMap(raw)!;
    expect(config['routing-mark'], 10);
    expect(config['values'], ['0b1010', 11, -3]);
    expect(tryParseYamlMap(encodeRuntimeYaml(config)), config);
  });

  test('only listeners colliding with the managed port are removed', () {
    final profile = Profile(
      id: 'listen',
      name: 'listen',
      updatedAt: DateTime(2026),
      rawYaml:
          'port: 7890\nsocks-port: 7891\nredir-port: 7890\ntproxy-port: 7890\nrules: []',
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

  test(
    'runtime never includes imported controller endpoints or credentials',
    () {
      const source = '''
external-controller: 127.0.0.1:9000
external-controller-tls: 127.0.0.1:9001
external-controller-unix: /tmp/example.sock
external-controller-pipe: demo-pipe
secret: private-test
tun: {file-descriptor: 12, enable: true}
rules: ["MATCH,DIRECT"]
''';
      final profile = Profile(
        id: 'test',
        name: 'Test',
        rawYaml: source,
        updatedAt: DateTime(2026),
      );
      for (final android in [true, false]) {
        final yaml = buildRuntimeConfig(
          profile: profile,
          settings: AppSettings(),
          isAndroid: android,
        );
        expect(yaml, isNot(contains('external-controller')));
        expect(yaml, isNot(contains('private-test')));
        expect(yaml, isNot(contains('file-descriptor')));
      }
      expect(profile.rawYaml, source);
    },
  );

  test('Android mode writes only replace the top-level scalar', () {
    const raw =
        'name: 场景\nsub: {mode: global}\nmode: rule # mode\nentry: "001"\n';
    expect(runtimeWithMode(raw, 'direct'), raw.replaceFirst('rule', 'direct'));
    for (final invalid in ['', 'null', '# empty', 'mode: []', 'rules: []']) {
      expect(() => runtimeWithMode(invalid, 'rule'), throwsFormatException);
    }
  });

  test('Android leaves process lookup to the platform default unless set', () {
    final profile = Profile(
      id: 'p_process',
      name: 'Process',
      rawYaml: 'find-process-mode: off\nrules: ["MATCH,DIRECT"]',
      updatedAt: DateTime(2026),
    );
    final implicit = tryParseYamlMap(
      buildRuntimeConfig(
        profile: null,
        settings: AppSettings(),
        isAndroid: true,
      ),
    )!;
    expect(implicit.containsKey('find-process-mode'), isFalse);
    final explicit = tryParseYamlMap(
      buildRuntimeConfig(
        profile: profile,
        settings: AppSettings(),
        isAndroid: true,
      ),
    )!;
    expect(explicit['find-process-mode'], 'off');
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

  test('mixed-port probe follows the effective listener bind address', () {
    Profile? profileWith(String yaml) => Profile(
      id: 'p_bind',
      name: 'Bind',
      rawYaml: yaml,
      updatedAt: DateTime(2026, 1, 1),
    );
    expect(runtimeBindHost(null), '127.0.0.1');
    expect(
      runtimeBindHost(profileWith('rules: ["MATCH,DIRECT"]')),
      '127.0.0.1',
    );
    expect(
      runtimeBindHost(
        profileWith('allow-lan: true\nbind-address: 192.168.1.10\nrules: []'),
      ),
      '192.168.1.10',
    );
    expect(
      runtimeBindHost(profileWith('allow-lan: true\nrules: []')),
      '0.0.0.0',
    );
    expect(
      runtimeBindHost(
        profileWith("allow-lan: true\nbind-address: '*'\nrules: []"),
      ),
      '0.0.0.0',
    );
    expect(
      runtimeBindHost(
        profileWith('allow-lan: true\nbind-address: localhost\nrules: []'),
      ),
      '127.0.0.1',
    );
    expect(
      runtimeBindHost(
        profileWith(
          "allow-lan: false\nbind-address: '192.168.1.10'\nrules: []",
        ),
      ),
      '127.0.0.1',
    );
    expect(
      runtimeBindHost(
        profileWith("allow-lan: true\nbind-address: '::'\nrules: []"),
      ),
      '::',
    );
  });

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
