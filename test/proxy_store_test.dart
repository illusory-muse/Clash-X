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
  Future<void> selectProxy(
    String group,
    String name, {
    String? revision,
  }) async {
    selected.add(name);
    if (name == 'B') await selecting?.future;
  }
}

void main() {
  late _Api api;
  late ProxyStore store;
  late List<String> errors;
  late int selections;
  late int changes;

  setUp(() async {
    api = _Api();
    changes = 0;
    selections = 0;
    errors = [];
    store = ProxyStore(
      apiProvider: () => api,
      modeProvider: () => 'rule',
      activeProfile: () => null,
      onChanged: () => changes++,
      onToast: errors.add,
      onProxySelected: () => selections++,
    );
    await store.fetch();
  });
  tearDown(() => api.close());

  test('polls notify only for changed groups or leaf counts', () async {
    expect(changes, 1);
    await store.fetch();
    expect(changes, 1);
    api.snapshot['A'] = {'type': 'Vless', 'alive': false};
    await store.fetch();
    expect(changes, 2);
    api.snapshot['G']['all'] = ['B', 'A'];
    await store.fetch();
    expect(changes, 3);
    api.snapshot['unused'] = {'type': 'Trojan'};
    await store.fetch();
    expect(changes, 4);
    api.snapshot['unused'] = {'type': 'Vmess'};
    await store.fetch();
    expect(changes, 4);
    expect(store.outboundTypes[('', 'unused')], 'Vmess');
    store.invalidate();
    expect(store.loaded, isFalse);
    await store.fetch();
    expect(store.loaded, isTrue);
    expect(changes, 5);
  });

  test('first poll confirms a local selection even when it matches', () async {
    await store.selectNode('B');
    expect(store.loaded, isTrue);
    expect(changes, 2);
    api.snapshot['G']['now'] = 'B';
    await store.fetch();
    expect(changes, 3);
    await store.fetch();
    expect(changes, 3);
  });

  test('old polls cannot restore groups after a profile switch', () async {
    api.polling = Completer();
    final old = store.fetch();
    store.invalidate();
    api.polling!.complete(api.snapshot);
    await old;
    expect(store.groups, isEmpty);
    expect(store.activeGroup, isEmpty);
    expect(store.leafNodeCount, 0);
    expect(store.outboundTypes, isEmpty);
    await store.selectNode('B');
    await store.testLatency();
    expect(api.selected, isEmpty);
    expect(api.delayed, isEmpty);
  });

  test('reconnect keeps the last list read-only until a fresh poll', () async {
    final group = store.currentGroup;
    store.invalidate(keepSnapshot: true);
    expect(store.currentGroup, same(group));
    expect(store.leafNodeCount, 2);
    expect(store.loaded, isTrue);
    await store.selectNode('B');
    await store.testLatency();
    expect(api.selected, isEmpty);
    expect(api.delayed, isEmpty);
    await store.fetch();
    await store.selectNode('B');
    expect(api.selected, ['B']);
  });

  test(
    'queued choices never cross a session or block its replacement',
    () async {
      final original = api;
      addTearDown(original.close);
      original.selecting = Completer();
      final first = store.selectNode('B');
      final queued = store.selectNode('A');
      await Future<void>.delayed(Duration.zero);
      expect(original.selected, ['B']);
      store.invalidate(keepSnapshot: true);
      api = _Api();
      await store.fetch();
      await store.selectNode('B');
      original.selecting!.completeError(ApiException.timeout());
      await Future.wait([first, queued]);
      expect(original.selected, ['B']);
      expect(api.selected, ['B']);
      expect(store.currentGroup!.now, 'B');
      expect(selections, 1);
      expect(errors, isEmpty);
    },
  );

  test('a queued choice checks the session again before dispatch', () async {
    final original = api;
    addTearDown(original.close);
    final queued = store.selectNode('B');
    api = _Api();
    await queued;
    expect(original.selected, isEmpty);
    expect(api.selected, isEmpty);
  });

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
      expect(store.currentGroup!.nodes.first.delay, isNull);
      expect(store.testingLatency, isTrue);
      expect(store.isLatencyPending('A'), isTrue);
      expect(store.isLatencyPending('B'), isFalse);
      expect(changes, 3);
      api.delayed['A']!.complete(null);
      await test;
      api.polling!.complete(api.snapshot);
      await fetch;
      expect(store.testingLatency, isFalse);
      expect(store.currentGroup!.nodes.map((n) => n.delay), [0, 26]);
      expect(changes, 4);
      api.snapshot['A'] = {
        'type': 'Vless',
        'alive': false,
        'history': [
          {'delay': 0},
        ],
      };
      api.snapshot['B'] = {
        'type': 'Vmess',
        'history': [
          {'delay': 26},
        ],
      };
      await store.fetch();
      expect(changes, 5);
      await store.fetch();
      expect(changes, 5);
      expect(errors, isEmpty);
    },
  );

  test(
    'ending a session cancels pending delays without touching the next one',
    () async {
      final group = store.currentGroup;
      final test = store.testLatency();
      await store.fetch();
      expect(store.currentGroup, same(group));
      expect(changes, 2);
      store.invalidate();
      await store.fetch();
      api.delayed['A']!.complete(31);
      api.delayed['B']!.complete(42);
      await test;
      expect(store.testingLatency, isFalse);
      expect(store.currentGroup!.nodes.map((n) => n.delay), [null, null]);
    },
  );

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
