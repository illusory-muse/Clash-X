import 'dart:async';

import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/state/features/proxy_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://127.0.0.1:5555', secret: '');

  final delayed = <String, Completer<int?>>{};
  final selected = <String>[];
  final snapshot = <String, dynamic>{
    'A': {'type': 'Vless'},
    'B': {'type': 'Vmess'},
    'G': {
      'type': 'Selector',
      'all': ['A', 'B'],
      'now': 'A',
    },
    'GLOBAL': {
      'type': 'Selector',
      'all': ['B', 'A'],
      'now': 'B',
    },
  };
  Completer<Map<String, dynamic>>? polling;
  Completer<void>? selecting;

  @override
  Future<Map<String, dynamic>> getProxies() =>
      polling?.future ?? Future.value(snapshot);

  @override
  Future<Map<String, dynamic>> getProviderProxies() async => {};

  @override
  Future<int?> getDelay(
    String proxyName, {
    String url = '',
    int timeout = 6000,
  }) => (delayed[proxyName] = Completer<int?>()).future;

  @override
  Future<void> selectProxy(String group, String name) async {
    selected.add(name);
    if (name == 'B') await selecting?.future;
  }
}

void main() {
  late _Api api;
  late ProxyStore store;
  late List<String> errors;
  late int selections;

  setUp(() async {
    api = _Api();
    selections = 0;
    errors = [];
    store = ProxyStore(
      apiProvider: () => api,
      modeProvider: () => 'rule',
      activeProfile: () => null,
      onChanged: () {},
      onToast: errors.add,
      onProxySelected: () => selections++,
    );
    await store.fetch();
  });
  tearDown(() => api.close());

  test(
    'delay results immediately update every group, ignoring pre-test polls',
    () async {
      api.polling = Completer();
      final fetch = store.fetch();
      final test = store.testLatency();
      expect(store.testingLatency, isTrue);
      api.delayed['B']!.complete(26);
      await Future<void>.delayed(Duration.zero);
      expect(store.currentGroup!.nodes.last.delay, 26);
      expect(store.groups.last.nodes.first.delay, 26);
      expect(store.isLatencyPending('A'), isTrue);
      expect(store.isLatencyPending('B'), isFalse);
      api.delayed['A']!.complete(null);
      await test;
      api.polling!.complete(api.snapshot);
      await fetch;
      expect(store.testingLatency, isFalse);
      expect(store.currentGroup!.nodes.map((n) => n.delay), [0, 26]);
      expect(errors, isEmpty);
    },
  );

  test(
    'ending a session cancels pending delays without touching the next one',
    () async {
      final test = store.testLatency();
      store.invalidate();
      await store.fetch();
      api.delayed['A']!.complete(31);
      api.delayed['B']!.complete(42);
      await test;
      expect(store.testingLatency, isFalse);
      expect(store.isLatencyPending('A'), isFalse);
      expect(store.currentGroup!.nodes.map((n) => n.delay), [null, null]);
    },
  );

  test(
    'single node test only marks that node pending and records timeout',
    () async {
      final pending = store.testNodeLatency('B');
      await Future<void>.delayed(Duration.zero);
      expect(store.isLatencyPending('B'), isTrue);
      expect(store.isLatencyPending('A'), isFalse);
      expect(store.testingLatency, isFalse);
      api.delayed['B']!.complete(31);
      await pending;
      expect(store.isLatencyPending('B'), isFalse);
      expect(store.groups.last.nodes.first.delay, 31);
      expect(store.currentGroup!.nodes.last.delay, 31);

      final timeout = store.testNodeLatency('A');
      await Future<void>.delayed(Duration.zero);
      expect(store.isLatencyPending('A'), isTrue);
      expect(store.groups.last.nodes.last.delay, isNull);
      api.delayed['A']!.complete(null);
      await timeout;
      expect(store.isLatencyPending('A'), isFalse);
      expect(store.currentGroup!.nodes.first.delay, 0);
      expect(store.groups.last.nodes.last.delay, 0);
      expect(errors, isEmpty);
    },
  );

  test('ending a session cancels a pending single node test', () async {
    final pending = store.testNodeLatency('B');
    await Future<void>.delayed(Duration.zero);
    expect(store.isLatencyPending('B'), isTrue);
    store.invalidate();
    expect(store.isLatencyPending('B'), isFalse);
    api.delayed['B']!.complete(44);
    await pending;
    expect(store.currentGroup!.nodes.last.delay, isNull);
  });

  test(
    'a quick second selection wins over the first request and older polling',
    () async {
      api.polling = Completer();
      final fetch = store.fetch();
      api.selecting = Completer();
      final first = store.selectNode('B');
      final second = store.selectNode('A');
      await Future<void>.delayed(Duration.zero);
      expect(api.selected, ['B']);
      expect(store.currentGroup!.now, 'B');
      api.polling!.complete(api.snapshot);
      await fetch;
      expect(store.currentGroup!.now, 'B');
      api.selecting!.complete();
      await Future.wait([first, second]);
      expect(api.selected, ['B', 'A']);
      expect(store.currentGroup!.now, 'A');
      expect(selections, 2);
      expect(errors, isEmpty);
    },
  );
}
