import 'package:clashx/models/models.dart';
import 'package:clashx/utils/format.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('proxy-provider summaries do not report inline or provider counts', () {
    final summary = profileSummary(
      'proxies:\n  - {name: inline, type: direct}\n'
      'proxy-providers:\n  provider: {type: http, url: https://example.invalid}',
    );
    expect(summary.nodeCount, 1);
    expect(summary.hasProxyProviders, isTrue);
    final profile = Profile(
      id: 'p',
      name: 'provider',
      rawYaml:
          'proxy-providers:\n  provider: {type: http, url: https://example.invalid}',
      updatedAt: DateTime(2025),
    );
    expect(profile.nodeCount, 0);
    expect(profile.hasProxyProviders, isTrue);
    expect(
      profileSummary('proxies: [{name: a, type: direct}]').hasProxyProviders,
      isFalse,
    );
  });

  test(
    'pending profile summary distinguishes active loading from inactive',
    () {
      final updated = DateTime(2025);
      expect(
        formatProfileSummary(null, updated, loading: true),
        startsWith('正在加载节点 · '),
      );
      expect(formatProfileSummary(null, updated), startsWith('应用后统计 · '));
      expect(formatProfileSummary(8, updated), startsWith('8 节点 · '));
    },
  );
}
