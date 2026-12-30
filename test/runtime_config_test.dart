import 'package:clashx/models/models.dart';
import 'package:clashx/domain/runtime_config.dart';
import 'package:clashx/domain/runtime_yaml.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter_test/flutter_test.dart';

const _ipv6BlockRule = 'IP-CIDR6,::/0,REJECT,no-resolve';

Profile _profile(String yaml, {String url = ''}) => Profile(
  id: 'test',
  name: 'Test',
  rawYaml: yaml,
  url: url,
  updatedAt: DateTime(2026),
);

void main() {
  for (final url in ['', 'https://example.org/profile']) {
    test('group fallbacks are left to the profile and Mihomo: $url', () {
      const raw = '''
proxy-groups:
  - {name: Implicit, type: select, use: [remote]}
  - {name: Blank, type: select, empty-fallback: ' '}
  - {name: Null, type: select, empty-fallback: null}
  - {name: Explicit, type: select, EMPTY-FALLBACK: DIRECT}
  - {name: Named, type: select, empty-fallback: Backup}
  - {name: Block, type: select, empty-fallback: REJECT}
rules: [MATCH]
''';
      final profile = _profile(raw, url: url);
      for (final android in [true, false]) {
        final rendered = buildRuntimeConfig(
          profile: profile,
          routing: AppSettings().routing,
          isAndroid: android,
        );
        expect(
          tryParseYamlMap(rendered)!['proxy-groups'],
          tryParseYamlMap(raw)!['proxy-groups'],
        );
      }
      expect(profile.rawYaml, raw);
      final duplicate = tryParseYamlMap(
        buildRuntimeConfig(
          profile: _profile(
            raw.replaceFirst(
              "empty-fallback: ' '",
              'empty-fallback: REJECT, Empty-Fallback: DIRECT',
            ),
            url: url,
          ),
          routing: AppSettings().routing,
          isAndroid: true,
        ),
      )!;
      final normalized = (duplicate['proxy-groups'] as List)[1] as Map;
      expect(normalized['empty-fallback'], 'REJECT');
      expect(normalized.keys.where((k) => k.toString().toLowerCase() == 'empty-fallback'), hasLength(1));
    });
  }

  test('runtime IPv6 block rule matches the policy contract', () {
    expect(runtimeIPv6BlockRule, _ipv6BlockRule);
  });

  test('keeps the original routing rules and applies runtime settings', () {
    final profile = _profile('''
mode: rule
proxies:
  - { name: HK, type: trojan, server: example.com, port: 443, password: x }
proxy-groups:
  - { name: Proxy, type: select, proxies: [HK, DIRECT] }
rules:
  - MATCH,Proxy
''');
    final settings = AppSettings(mode: 'global');
    final yaml = buildRuntimeConfig(
      profile: profile,
      routing: settings.routing,
      mixedPort: 7899,
      isAndroid: false,
    );
    expect(yaml, contains('mode: global'));
    expect(yaml, contains('mixed-port: 7899'));
    expect(tryParseYamlMap(yaml)!['rules'], [_ipv6BlockRule, 'MATCH,Proxy']);
    expect(yaml, isNot(contains('file-descriptor')));
    expect(yaml, contains('MATCH,Proxy'));
  });

  test('only platform settings change for a provider-backed subscription', () {
    const raw = '''
proxy-providers:
  remote:
    type: http
    url: https://example.org/nodes
    interval: 3600
    filter: '^A'
    health-check: {enable: true, url: https://example.org/ping, interval: 300}
proxy-groups:
  - {name: Main, type: select, use: [remote]}
rules: ['MATCH,Main']
''';
    final source = tryParseYamlMap(raw)!;
    final profile = _profile(raw, url: 'https://example.org/profile');
    for (final android in [false, true]) {
      for (final tun in [false, true]) {
        final rendered = buildRuntimeConfig(
          profile: profile,
          routing: (mode: 'rule', tunEnabled: tun),
          isAndroid: android,
        );
        final runtime = tryParseYamlMap(rendered)!;
        for (final key in source.keys) {
          if (key == 'rules') continue;
          expect(runtime[key], source[key], reason: key);
        }
        expect(runtime['rules'], [_ipv6BlockRule, 'MATCH,Main']);
        expect(runtime, isNot(contains('log-level')));
        expect(runtime, isNot(contains('unified-delay')));
        expect(runtime['allow-lan'], isFalse);
        expect(runtime['ipv6'], isFalse);
        if (!android && !tun) expect(runtime, isNot(contains('dns')));
      }
    }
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
      final profile = _profile(raw);
      final yaml = buildRuntimeConfig(
        profile: profile,
        routing: AppSettings().routing,
        isAndroid: false,
      );
      final source = tryParseYamlMap(raw)!;
      final config = tryParseYamlMap(yaml)!;
      expect(config['proxies'], source['proxies']);
      expect(config['dns'], {
        ...(source['dns'] as Map<String, dynamic>),
        'fake-ip-range': '198.18.0.1/16',
        'ipv6': false,
      });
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
      final profile = _profile(raw);
      final yaml = buildRuntimeConfig(
        profile: profile,
        routing: AppSettings().routing,
        isAndroid: false,
      );
      expect(yaml, isNot(contains('hidden')));
      expect(yaml, isNot(contains('external-controller')));
      expect(yaml, isNot(contains('file-descriptor')));
      final doc = tryParseYamlMap(yaml)!;
      expect(doc['mixed-port'], 7890);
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
    'mixed-port is owned by Clash-X instead of the profile',
    () {
      final rest = tryParseYamlMap(
        buildRuntimeConfig(
          profile: null,
          routing: AppSettings().routing,
          isAndroid: false,
        ),
      )!;
      expect(rest['mixed-port'], 7890);
      expect(rest, isNot(contains('unified-delay')));
      expect(rest['allow-lan'], isFalse);
      expect(rest['ipv6'], isFalse);
      expect(rest, isNot(contains('log-level')));
      expect(rest.containsKey('find-process-mode'), isFalse);

      const raw = '''
mixed-port: 3456
port: 3456
socks-port: 3456
redir-port: 7890
tproxy-port: 7890
rules: ['MATCH,DIRECT']
''';
      final source = _profile(raw);
      final settings = AppSettings();
      Map<String, dynamic> runtime(int? override) => tryParseYamlMap(
        buildRuntimeConfig(
          profile: source,
          routing: settings.routing,
          isAndroid: false,
          mixedPort: override,
        ),
      )!;
      final preferred = runtime(null);
      expect(preferred['mixed-port'], 7890);
      for (final field in ['port', 'socks-port', 'redir-port', 'tproxy-port']) {
        expect(preferred.containsKey(field), isFalse, reason: field);
      }
      final explicit = runtime(7777);
      expect(explicit['mixed-port'], 7777);
      for (final field in ['port', 'socks-port', 'redir-port', 'tproxy-port']) {
        expect(explicit.containsKey(field), isFalse, reason: field);
      }
      expect(settings.toJson(), isNot(contains('mixedPort')));
      expect(source.rawYaml, raw);
    },
  );

  test('runtime defaults never override explicit profile policy fields', () {
    for (final value in ['true', 'false']) {
      final runtime = tryParseYamlMap(
        buildRuntimeConfig(
          profile: _profile('''
mode: direct
unified-delay: $value
ipv6: $value
allow-lan: $value
log-level: warning
find-process-mode: strict
rules: ['MATCH,DIRECT']
'''),
          routing: AppSettings(mode: 'rule').routing,
          isAndroid: false,
        ),
      )!;
      expect(runtime['mode'], 'rule');
      expect(runtime['unified-delay'], value == 'true');
      expect(runtime['ipv6'], value == 'true');
      expect(runtime['allow-lan'], isFalse);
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
      expect(runtimeUnifiedDelay(_profile(raw)), expected, reason: raw);
    }
    expect(runtimeUnifiedDelay(null), isFalse);
    expect(runtimeUnifiedDelay(_profile('unified-delay: true\n')), isTrue);
  });

  test(
    'desktop TUN and DNS defaults merge beneath explicit profile values',
    () {
      final source = _profile('''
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
''');
      final config = tryParseYamlMap(
        buildRuntimeConfig(
          profile: source,
          routing: AppSettings(tunEnabled: true).routing,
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
      expect(tun['inet6-address'], ['fdfe:dcba:9876::1/126']);
      expect(tun.containsKey('file-descriptor'), isFalse);
      final dns = config['dns'] as Map<String, dynamic>;
      expect(dns['enable'], isFalse);
      expect(dns['ipv6'], isFalse);
      expect(dns['enhanced-mode'], 'redir-host');
      expect(dns['nameserver'], ['1.1.1.1']);
      expect(dns['fake-ip-filter'], ['+.lan']);
      expect(
        dns,
        {
          ...(tryParseYamlMap(source.rawYaml)!['dns'] as Map<String, dynamic>),
          'fake-ip-range': '198.18.0.1/16',
          'ipv6': false,
        },
      );
      expect(config['rules'], [_ipv6BlockRule, 'MATCH,DIRECT']);
      final partial = tryParseYamlMap(
        buildRuntimeConfig(
          profile: _profile('tun: {mtu: 1380}\nrules: []'),
          routing: AppSettings(tunEnabled: true).routing,
          isAndroid: false,
        ),
      )!;
      final merged = partial['tun'] as Map<String, dynamic>;
      expect(merged['enable'], isTrue);
      expect(merged['mtu'], 1380);
      expect(merged['stack'], 'mixed');
      expect(merged, isNot(contains('auto-route')));
      expect(merged, isNot(contains('auto-detect-interface')));
      expect(merged['dns-hijack'], ['any:53']);
      expect((partial['dns'] as Map)['enhanced-mode'], 'fake-ip');
      expect((partial['dns'] as Map)['fake-ip-range'], '198.18.0.1/16');
      expect((partial['dns'] as Map)['ipv6'], isFalse);
      expect(partial['rules'], [_ipv6BlockRule]);
      expect(source.rawYaml, contains('file-descriptor: 42'));
    },
  );

  test('TUN keeps its fixed dual-stack address across ipv6 policies', () {
    for (final ipv6 in [true, false]) {
      final source = _profile(
        'ipv6: $ipv6\ntun: {enable: true, inet6-address: [2001:db8::1/126]}\nrules: []',
      );
      final config = tryParseYamlMap(
        buildRuntimeConfig(
          profile: source,
          routing: AppSettings(tunEnabled: true).routing,
          isAndroid: false,
        ),
      )!;
      final tun = config['tun'] as Map<String, dynamic>;
      expect(tun['inet6-address'], ['fdfe:dcba:9876::1/126']);
    }
    final disabled = tryParseYamlMap(
      buildRuntimeConfig(
        profile: _profile(
          'ipv6: true\ntun: {enable: true, inet6-address: [2001:db8::1/126]}\nrules: []',
        ),
        routing: AppSettings(tunEnabled: false).routing,
        isAndroid: false,
      ),
    )!;
    expect(
      (disabled['tun'] as Map).containsKey('inet6-address'),
      isFalse,
    );
  });

  test('ipv6 policy follows the outer flag and blocks IPv6 before rules', () {
    Map<String, dynamic> render(String raw) => tryParseYamlMap(
      buildRuntimeConfig(
        profile: _profile(raw),
        routing: AppSettings().routing,
        isAndroid: false,
      ),
    )!;
    final disabled = render('''
ipv6: false
dns: {enable: true, ipv6: true, nameserver: [1.1.1.1]}
rules: ['DOMAIN,a.example,Proxy', 'MATCH,DIRECT']
''');
    expect(disabled['rules'], [
      _ipv6BlockRule,
      'DOMAIN,a.example,Proxy',
      'MATCH,DIRECT',
    ]);
    expect((disabled['dns'] as Map)['ipv6'], isFalse);
    final enabled = render('''
ipv6: true
dns: {enable: true, ipv6: false, nameserver: [1.1.1.1]}
rules: ['DOMAIN,a.example,Proxy', 'MATCH,DIRECT']
''');
    expect(enabled['rules'], ['DOMAIN,a.example,Proxy', 'MATCH,DIRECT']);
    expect((enabled['dns'] as Map)['ipv6'], isTrue);
    final existing = render('''
ipv6: false
rules: ['IP-CIDR6,::/0,REJECT,no-resolve', 'MATCH,DIRECT']
''');
    expect(existing['rules'], [_ipv6BlockRule, 'MATCH,DIRECT']);
    expect(render('ipv6: false')['rules'], [_ipv6BlockRule]);
  });

  test('runtime canonicalizes non-boolean ipv6 values before encoding', () {
    Map<String, dynamic> render(String raw) => tryParseYamlMap(
      buildRuntimeConfig(
        profile: _profile(raw),
        routing: AppSettings().routing,
        isAndroid: false,
      ),
    )!;
    for (final raw in [
      'ipv6:\nrules: ["MATCH,DIRECT"]\n',
      'ipv6: yes\nrules: ["MATCH,DIRECT"]\n',
    ]) {
      final expected = tryParseYamlMap(raw)!['ipv6'] == true;
      final config = render(raw);
      expect(config['ipv6'], isA<bool>(), reason: raw);
      expect(config['ipv6'], expected, reason: raw);
      expect(
        config['rules'],
        expected ? ['MATCH,DIRECT'] : [_ipv6BlockRule, 'MATCH,DIRECT'],
        reason: raw,
      );
    }
  });

  test('runtime stabilizes fake-ip-range across profiles and modes', () {
    const raw = '''
dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 28.0.0.1/8
  nameserver: [223.5.5.5]
rules: ['MATCH,DIRECT']
''';
    final profile = _profile(raw);
    Map<String, dynamic> render(Profile profile, {required bool tun}) =>
        tryParseYamlMap(
          buildRuntimeConfig(
            profile: profile,
            routing: AppSettings(tunEnabled: tun).routing,
            isAndroid: false,
          ),
        )!;

    for (final tun in [true, false]) {
      expect(
        (render(profile, tun: tun)['dns'] as Map)['fake-ip-range'],
        '198.18.0.1/16',
      );
    }

    final disabled = _profile(raw.replaceFirst('enable: true', 'enable: false'));
    final disabledTun = render(disabled, tun: true);
    expect((disabledTun['dns'] as Map)['enable'], isFalse);
    expect((disabledTun['dns'] as Map)['fake-ip-range'], '198.18.0.1/16');
  });

  test('runtime YAML groups top-level keys by logical section', () {
    final profile = _profile('''
custom: keep
rules: ['MATCH,DIRECT']
rule-providers: {r: {type: http, url: https://example.org/rules, behavior: domain}}
proxy-groups: [{name: G, type: select, use: [p]}]
proxies: [{name: n, type: socks5, server: 127.0.0.1, port: 1080}]
proxy-providers: {p: {type: http, url: https://example.org/list}}
dns: {enable: true, nameserver: [1.1.1.1]}
sniffer: {enable: false}
log-level: warning
''');
    final yaml = buildRuntimeConfig(
      profile: profile,
      routing: AppSettings(tunEnabled: true).routing,
      isAndroid: false,
    );
    final keys = RegExp(r'^([A-Za-z0-9_-]+):', multiLine: true)
        .allMatches(yaml)
        .map((match) => match.group(1))
        .toList();
    expect(keys, [
      'mixed-port',
      'allow-lan',
      'mode',
      'log-level',
      'ipv6',
      'sniffer',
      'tun',
      'dns',
      'proxy-providers',
      'proxies',
      'proxy-groups',
      'rule-providers',
      'rules',
      'custom',
    ]);
  });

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

  test('extra inbound ports are ignored regardless of the managed port', () {
    final profile = _profile(
      'port: 7890\nsocks-port: 7891\nredir-port: 7890\ntproxy-port: 7890\nrules: []',
    );
    Map<String, dynamic> runtime(int port) => tryParseYamlMap(
      buildRuntimeConfig(
        profile: profile,
        routing: AppSettings().routing,
        isAndroid: false,
        mixedPort: port,
      ),
    )!;
    for (final port in [7890, 7891]) {
      final config = runtime(port);
      expect(config['mixed-port'], port);
      for (final field in ['port', 'socks-port', 'redir-port', 'tproxy-port']) {
        expect(config.containsKey(field), isFalse, reason: '$port $field');
      }
    }
  });

  test(
    'runtime never includes imported controller endpoints or credentials',
    () {
      const source = '''
external-controller: 127.0.0.1:9000
external-controller-tls: 127.0.0.1:9001
external-controller-unix: /tmp/example.sock
external-controller-pipe: demo-pipe
external-ui: custom
external-ui-name: dashboard
external-ui-url: https://example.invalid/ui
secret: private-test
tun: {file-descriptor: 12, enable: true}
rules: ["MATCH,DIRECT"]
''';
      final profile = _profile(source);
      for (final android in [true, false]) {
        final yaml = buildRuntimeConfig(
          profile: profile,
          routing: AppSettings().routing,
          isAndroid: android,
        );
        expect(yaml, isNot(contains('external-controller')));
        expect(yaml, isNot(contains('external-ui')));
        expect(yaml, isNot(contains('private-test')));
        expect(yaml, isNot(contains('file-descriptor')));
      }
      expect(profile.rawYaml, source);
    },
  );

  test(
    'local and URL profiles use the same sanitized runtime',
    () {
      const raw = '''
<<: {allow-lan: true, bind-address: '0.0.0.0', socks-port: 2001}
mixed-port: 7899
port: 2000
redir-port: 2002
tproxy-port: 2003
ss-config: example
vmess-config: example
authentication: ['someone:example']
skip-auth-prefixes: [0.0.0.0/0]
lan-allowed-ips: [0.0.0.0/0]
lan-disallowed-ips: [192.0.2.0/24]
listeners: [{name: imported, type: http, port: 2004}]
tunnels: ['tcp,0.0.0.0:2005,example.invalid:443,DIRECT']
tuic-server: {enable: true, listen: ':2006'}
iptables: {enable: true}
ntp: {enable: true, write-to-system: true}
tun: {enable: true, file-descriptor: 42, auto-route: false, device: remote}
dns:
  <<: {listen: '0.0.0.0:2007'}
  nameserver: ['192.0.2.1']
external-ui: custom
external-ui-url: https://example.invalid/ui
external-controller: 0.0.0.0:2008
external-controller-cors: {allow-origins: ['*']}
external-controller-routing-mark: 7
external-doh-server: /dns-query
secret: hidden
geox-url: {geoip: https://example.invalid/geoip.dat}
geo-auto-update: true
interface-name: untrusted
routing-mark: 45
tls: {private-key: imported}
proxy-providers:
  remote: {type: http, url: https://example.invalid/list, path: runtime.yaml}
rule-providers:
  custom: {type: file, behavior: domain, path: ./custom.yaml}
rules: ['MATCH,DIRECT']
''';
      final remote = _profile(raw, url: 'https://example.invalid/');
      expect(validateProfileYaml(raw, subscription: true), isNull);
      expect(runtimeBindHost(remote), '127.0.0.1');
      expect(runtimeBindHost(_profile(raw)), '127.0.0.1');
      for (final profile in [remote, _profile(raw)]) {
        for (final android in [false, true]) {
          for (final tun in [false, true]) {
            final config = tryParseYamlMap(
              buildRuntimeConfig(
                profile: profile,
                routing: AppSettings(tunEnabled: tun).routing,
                isAndroid: android,
              ),
            )!;
            expect(config['allow-lan'], isFalse);
            expect(config['mixed-port'], 7890);
            for (final key in [
              'bind-address',
              'port',
              'socks-port',
              'redir-port',
              'tproxy-port',
              'ss-config',
              'vmess-config',
              'authentication',
              'skip-auth-prefixes',
              'lan-allowed-ips',
              'lan-disallowed-ips',
              'listeners',
              'tunnels',
              'tuic-server',
              'iptables',
              'ntp',
              'external-ui',
              'external-ui-url',
              'external-controller',
              'external-controller-cors',
              'external-controller-routing-mark',
              'external-doh-server',
              'secret',
              'tls',
            ]) {
              expect(config, isNot(contains(key)), reason: key);
            }
            expect(config['geox-url'], contains('geoip'));
            expect(config['geo-auto-update'], true);
            expect(config['interface-name'], 'untrusted');
            expect(config['routing-mark'], 45);
            expect(config['dns'], isNot(contains('listen')));
            expect(config['dns']['nameserver'], ['192.0.2.1']);
            expect(config['dns']['fake-ip-range'], '198.18.0.1/16');
            expect(config['proxy-providers']['remote'], isNot(contains('path')));
            expect(config['rule-providers']['custom']['path'], './custom.yaml');
            expect(config['rules'], [_ipv6BlockRule, 'MATCH,DIRECT']);
            if (android) {
              expect(config['tun'], {'enable': false});
            } else {
              expect(config['tun'], isNot(contains('file-descriptor')));
              expect(config['tun']['enable'], tun);
              expect(config['tun']['device'], 'remote');
              expect(config['tun']['auto-route'], false);
            }
          }
        }
      }
      expect(remote.rawYaml, raw);
    },
  );

  test(
    'local edits stay flexible while subscription ingress requires a routing section',
    () {
      for (final raw in [
        'mode: rule',
        'rules: []',
        'tun: {enable: true}',
        'dns: {enable: false}',
      ]) {
        expect(validateProfileYaml(raw), isNull);
        expect(validateProfileYaml(raw, subscription: true), isNotNull);
      }
    },
  );

  test(
    'subscription providers use unambiguous case-insensitive source fields',
    () {
      const yaml = '''
proxy-providers: {server: {Type: http, URL: https://example.org/list, Path: runtime.yaml}}
rule-providers: {rules: {URL: null, TYPE: file, PATH: rules/safe.yaml}}
''';
      String render(String raw) => buildRuntimeConfig(
        profile: _profile(raw, url: 'https://example.org'),
        routing: AppSettings().routing,
        isAndroid: true,
      );
      expect(validateProfileYaml(yaml, subscription: true), isNull);
      final doc = tryParseYamlMap(render(yaml))!;
      expect(doc['proxy-providers']['server'], {
        'type': 'http',
        'url': 'https://example.org/list',
      });
      expect(doc['rule-providers']['rules'], {
        'type': 'file',
        'path': 'rules/safe.yaml',
      });
      final emptyPort = yaml.replaceFirst(
        'example.org/list',
        'example.org:/list',
      );
      expect(validateProfileYaml(emptyPort, subscription: true), isNotNull);
      final duplicateUrl = yaml.replaceFirst('URL: null', 'URL: null, url: x');
      expect(validateProfileYaml(duplicateUrl, subscription: true), isNotNull);
      final dropped = tryParseYamlMap(render(duplicateUrl))!;
      expect(
        (dropped['rule-providers'] as Map?)?.containsKey('rules'),
        isNot(true),
      );
      for (final field in [
        'type: file',
        'Url: https://example.net',
        'pAtH: foo',
        'path: false',
      ]) {
        final duplicate = yaml.replaceFirst('Type: http', 'Type: http, $field');
        expect(validateProfileYaml(duplicate, subscription: true), isNotNull);
        final doc = tryParseYamlMap(render(duplicate))!;
        expect(
          (doc['proxy-providers'] as Map?)?.containsKey('server'),
          isNot(true),
          reason: field,
        );
      }
    },
  );

  test('empty subscription sections require a usable sibling', () {
    const provider =
        'proxy-providers:\n  Servers: {type: http, url: https://example.invalid/sub}\n';
    const empty = 'proxies:\nrules:\nrule-providers:\n';
    expect(validateProfileYaml(empty, subscription: true), isNotNull);
    expect(validateProfileYaml('$empty$provider', subscription: true), isNull);
  });

  test('Android leaves process lookup to the platform default unless set', () {
    final profile = _profile('find-process-mode: off\nrules: ["MATCH,DIRECT"]');
    final implicit = tryParseYamlMap(
      buildRuntimeConfig(
        profile: null,
        routing: AppSettings().routing,
        isAndroid: true,
      ),
    )!;
    expect(implicit.containsKey('find-process-mode'), isFalse);
    final explicit = tryParseYamlMap(
      buildRuntimeConfig(
        profile: profile,
        routing: AppSettings().routing,
        isAndroid: true,
      ),
    )!;
    expect(explicit['find-process-mode'], 'off');
  });

  test('android local-only runtime still prepares DNS for later VPN mode', () {
    final yaml = buildRuntimeConfig(
      profile: null,
      routing: AppSettings().routing,
      isAndroid: true,
    );
    final map = tryParseYamlMap(yaml)!;
    final tun = map['tun'] as Map;
    expect(tun['enable'], isFalse);
    expect(tun.containsKey('file-descriptor'), isFalse);
    final dns = map['dns'] as Map;
    expect(dns['enable'], isTrue);
    expect(dns['nameserver'], isNotEmpty);
    expect(dns['ipv6'], isFalse);
    expect(dns['enhanced-mode'], 'fake-ip');
    expect(dns['fake-ip-range'], '198.18.0.1/16');
  });

  test('Android keeps custom resolvers when preparing VPN DNS', () {
    const raw = '''
mode: rule
dns:
  enable: false
  enhanced-mode: redir-host
  fake-ip-range: 192.0.2.1/24
  ipv6: true
  default-nameserver: [1.1.1.1]
  nameserver: [223.5.5.5]
  nameserver-policy: {'+.example.org': '119.29.29.29'}
  fake-ip-filter: ['+.lan']
rules:
  - MATCH,DIRECT
''';
    final expected = tryParseYamlMap(raw)!['dns'] as Map;
    expected['enable'] = true;
    expected['enhanced-mode'] = 'fake-ip';
    expected['fake-ip-range'] = '198.18.0.1/16';
    expected['ipv6'] = false;
    for (final url in ['', 'https://example.org/profile']) {
      final yaml = buildRuntimeConfig(
        profile: _profile(raw, url: url),
        routing: AppSettings().routing,
        isAndroid: true,
      );
      expect(tryParseYamlMap(yaml)!['dns'], expected);
    }
  });

  test(
    'Android runtime never persists a previous or imported TUN descriptor',
    () {
      final profile = _profile(
        'tun: {enable: true, file-descriptor: 42}\nrules: ["MATCH,DIRECT"]',
      );
      final yaml = buildRuntimeConfig(
        profile: profile,
        routing: AppSettings().routing,
        isAndroid: true,
      );
      expect(tryParseYamlMap(yaml)!['tun'], {'enable': false});
      expect(yaml, isNot(contains('file-descriptor')));
    },
  );

  test('empty runtime config starts core without a profile', () {
    final yaml = buildRuntimeConfig(
      profile: null,
      routing: AppSettings().routing,
      isAndroid: false,
    );
    expect(yaml, contains('MATCH,DIRECT'));
    expect(yaml, isNot(contains('proxies:')));
    expect(yaml, contains('tun'));
    expect(yaml, contains('enable: false'));
  });

  test('mixed-port probe always uses the loopback listener', () {
    for (final profile in [
      null,
      _profile('rules: ["MATCH,DIRECT"]'),
      _profile('allow-lan: true\nbind-address: 192.168.1.10\nrules: []'),
      _profile("allow-lan: true\nbind-address: '::'\nrules: []"),
    ]) {
      expect(runtimeBindHost(profile), '127.0.0.1');
    }
  });

  test('settings round-trip independent proxy, resume and window state', () {
    final settings = AppSettings(
      resumeTunEnabled: true,
      resumeSystemProxyEnabled: true,
      perApp: PerAppRules(
        mode: 'whitelist',
        whitelist: ['com.example.app'],
        blacklist: ['com.example.other'],
      ),
      windowWidth: 1280,
      windowHeight: 800,
    );
    final saved = settings.toJson();
    final round = AppSettings.fromJson(saved);
    expect(round.toJson(), saved);
    expect(round.proxyEnabled, isFalse);
    expect(round.resumeTunEnabled, isTrue);
    expect(round.resumeSystemProxyEnabled, isTrue);
  });

  test(
    'missing per-app rules default to all without resetting other settings',
    () {
      final data = AppSettings(darkMode: true, mode: 'direct').toJson()
        ..remove('perApp');
      final settings = AppSettings.fromJson(data);
      expect(settings.perApp.mode, 'all');
      expect(settings.perApp.whitelist, isEmpty);
      expect(settings.perApp.blacklist, isEmpty);
      expect(settings.darkMode, isTrue);
      expect(settings.mode, 'direct');
    },
  );
}
