import 'package:clashx/domain/proxy_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('delay uses the last numeric sample, including a timeout', () {
    int? delay(Object? history) =>
        parseProxyEntry('A', {'history': history}).delay;
    expect(delay(null), isNull);
    expect(delay([]), isNull);
    expect(
      delay([
        null,
        {'delay': '5'},
      ]),
      isNull,
    );
    expect(
      delay([
        {'delay': 12},
        {'delay': 34.7},
        {},
        null,
      ]),
      34,
    );
    expect(
      delay([
        {'delay': 12},
        {'delay': 0},
        {'delay': 'bad'},
      ]),
      0,
    );
  });

  test('merges provider nodes and builds selectable provider groups', () {
    final raw = <String, dynamic>{
      'GLOBAL': {
        'name': 'GLOBAL',
        'type': 'Selector',
        'now': 'DIRECT',
        'all': ['DIRECT', 'REJECT', 'dx4600', 'Xin', 'UGOS'],
      },
      'Xin': {
        'name': 'Xin',
        'type': 'Selector',
        'now': 'Oracle-X',
        'all': ['AWS-X', 'Oracle-X', 'HK-X', 'ZGO-US'],
      },
      'UGOS': {
        'name': 'UGOS',
        'type': 'Selector',
        'now': 'DIRECT',
        'all': ['DIRECT', 'dx4600', 'UGreen'],
      },
      'DIRECT': {'name': 'DIRECT', 'type': 'Direct', 'alive': true},
      'REJECT': {'name': 'REJECT', 'type': 'Reject', 'alive': true},
      'dx4600': {'name': 'dx4600', 'type': 'Vmess', 'alive': true},
    };
    final providers = <String, dynamic>{
      'UGOS': {
        'name': 'UGOS',
        'vehicleType': 'Compatible',
        'proxies': [
          {'name': 'DIRECT', 'type': 'Direct'},
          {'name': 'dx4600', 'type': 'Vmess'},
        ],
      },
      'edge': {
        'name': 'edge',
        'vehicleType': 'HTTP',
        'proxies': [
          {
            'name': 'UGreen',
            'type': 'Vmess',
            'alive': true,
            'history': [
              {'delay': 123},
            ],
          },
        ],
      },
      'private': {
        'name': 'private',
        'vehicleType': 'HTTP',
        'proxies': [
          {'name': 'AWS-X', 'type': 'Vless', 'alive': true, 'history': []},
          {
            'name': 'Oracle-X',
            'type': 'Vless',
            'alive': true,
            'history': [
              {'delay': 88},
            ],
          },
          {'name': 'HK-X', 'type': 'Vless', 'alive': true, 'history': []},
          {'name': 'ZGO-US', 'type': 'Vless', 'alive': true, 'history': []},
        ],
      },
    };

    final parsed = parseProxies(raw, providers, ['Xin', 'UGOS']);
    expect(parsed.groups.map((g) => g.name).toList(), [
      'Xin',
      'UGOS',
      'GLOBAL',
    ]);
    final xin = parsed.groups.first;
    expect(xin.nodes.map((n) => n.name).toList(), [
      'AWS-X',
      'Oracle-X',
      'HK-X',
      'ZGO-US',
    ]);
    expect(xin.nodes.every((n) => n.type == 'Vless'), isTrue);
    expect(xin.nodes.every((n) => n.providerName == 'private'), isTrue);
    expect(xin.nodes[0].delay, isNull);
    expect(xin.nodes[1].delay, 88);
    final ugos = parsed.groups[1];
    expect(
      ugos.nodes.firstWhere((n) => n.name == 'UGreen').providerName,
      'edge',
    );
    expect(ugos.nodes.firstWhere((n) => n.name == 'UGreen').delay, 123);
    // dx4600 + UGreen + 4 private nodes, no DIRECT/REJECT/groups.
    expect(parsed.leafNodeCount, 6);
  });
}
