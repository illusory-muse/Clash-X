import 'package:clashx/models/models.dart';
import 'package:clashx/services/runtime_config.dart';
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
    final yaml = buildRuntimeConfig(profile: profile, settings: settings, isAndroid: false);
    expect(yaml, contains('mode: global'));
    expect(yaml, contains('mixed-port: 7899'));
    expect(yaml, contains('DOMAIN-SUFFIX,local,DIRECT'));
    expect(yaml, isNot(contains('file-descriptor')));
    expect(yaml, contains('MATCH,Proxy'));
  });

  test('android runtime injects tun fd', () {
    final profile = Profile(
      id: 'p2',
      name: 'Starter',
      rawYaml: starterRawYaml,
      updatedAt: DateTime(2026, 1, 1),
    );
    final yaml = buildRuntimeConfig(
      profile: profile,
      settings: AppSettings(),
      isAndroid: true,
      androidFd: 42,
    );
    expect(yaml, contains('file-descriptor: 42'));
    expect(yaml, contains('enable: true'));
  });
}
