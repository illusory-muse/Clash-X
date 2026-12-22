import 'dart:convert';

import 'package:clashx/models/models.dart';
import 'package:clashx/utils/format.dart';
import 'package:clashx/utils/profile_yaml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'profile decoding recovers good records without inventing replacement fields',
    () {
      final original = Profile(
        id: 'a',
        name: 'Test',
        rawYaml: 'mode: rule',
        updatedAt: DateTime(2026),
      ).toJson();
      final records = [
        original,
        {...original, 'id': 'b', 'updatedAt': 12},
        {...original, 'id': 'c', 'updatedAt': 'invalid'},
        {...original, 'id': 'd', 'name': '  '},
        {...original, 'id': 'e', 'rawYaml': ''},
        {...original, 'id': 'f', 'url': false},
        {...original, 'id': null},
        original,
        null,
        'invalid',
      ];
      final read = Profile.recover(records);
      expect(read.damaged, true);
      expect(read.profiles.single.toJson(), original);
      expect(Profile.decodeList(jsonEncode(records)).single.toJson(), original);
      expect(Profile.decodeList('[]'), isEmpty);
      for (final invalid in ['[null]', '', '{', '{}']) {
        expect(() => Profile.decodeList(invalid), throwsFormatException);
      }
    },
  );

  test(
    'large alias expansions and deep documents are not rendered or summarized',
    () {
      final aliases = [
        'a: &a ${'x' * 1024}',
        'b: &b [${List.filled(100, '*a').join(',')}]',
        'proxies: [${List.filled(100, '*b').join(',')}]',
      ].join('\n');
      for (final source in [aliases, 'proxies: ${'[' * 70}node${']' * 70}']) {
        expect(() => tryParseYamlMap(source), throwsFormatException);
        expect(profileSummary(source).nodeCount, 0);
      }
    },
  );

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
