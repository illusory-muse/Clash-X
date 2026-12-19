import 'package:clashx/models/models.dart';
import 'package:clashx/services/proxy_parser.dart';
import 'package:clashx/state/app_controller.dart';
import 'package:flutter_test/flutter_test.dart';

ProxyGroup _group(
  String name, {
  String type = 'Selector',
  List<ProxyEntry>? nodes,
}) => ProxyGroup(
  name: name,
  type: type,
  now: '',
  all: const [],
  nodes: nodes ?? [],
);

void main() {
  test(
    'GLOBAL is hidden outside global mode and first inside global mode',
    () async {
      final controller = AppController()
        ..settings = AppSettings(mode: 'rule')
        ..proxyGroups = [_group('Xin'), _group('UGOS'), _group('GLOBAL')]
        ..activeGroup = 'Xin';

      expect(controller.visibleProxyGroups.map((g) => g.name), ['Xin', 'UGOS']);
      expect(controller.currentGroup?.name, 'Xin');

      await controller.setMode('global');
      expect(controller.visibleProxyGroups.map((g) => g.name), [
        'GLOBAL',
        'Xin',
        'UGOS',
      ]);
      expect(controller.activeGroup, 'GLOBAL');
      expect(controller.currentGroup?.name, 'GLOBAL');

      await controller.setMode('direct');
      expect(controller.visibleProxyGroups.map((g) => g.name), ['Xin', 'UGOS']);
      expect(controller.currentGroup?.name, 'Xin');

      await controller.setMode('global');
      await controller.setMode('rule');
      expect(controller.visibleProxyGroups.map((g) => g.name), ['Xin', 'UGOS']);
      expect(controller.activeGroup, 'Xin');
      controller.dispose();
    },
  );

  test('DIRECT is latency-testable while REJECT and groups are not', () {
    final direct = ProxyEntry(name: 'DIRECT', type: 'Direct');
    final reject = ProxyEntry(name: 'REJECT', type: 'Reject');
    final node = ProxyEntry(name: 'HK-X', type: 'Vless');
    final group = ProxyEntry(name: 'Xin', type: 'Selector');
    final builtinByName = ProxyEntry(name: 'REJECT-DROP', type: 'Direct');
    expect(isLatencyTestable(direct), isTrue);
    expect(isLatencyTestable(node), isTrue);
    expect(isLatencyTestable(reject), isFalse);
    expect(isLatencyTestable(group), isFalse);
    expect(isLatencyTestable(builtinByName), isFalse);
  });
}
