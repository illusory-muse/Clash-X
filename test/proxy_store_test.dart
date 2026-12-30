import 'dart:async';

import 'package:clashx/services/mihomo_api.dart';
import 'package:clashx/state/features/proxy_store.dart';
import 'package:clashx/utils/serial_executor.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeProbeJob {
  _FakeProbeJob({required this.id, required this.leaves, required this.groups});

  final String id;
  final List<String> leaves;
  final List<String> groups;
  final Map<String, int?> results = {};
  final Set<String> applied = {};
  Completer<void> changed = Completer<void>();
  bool canceled = false;

  bool get done => leaves.every(applied.contains);

  void notify() {
    final current = changed;
    if (!current.isCompleted) current.complete();
    changed = Completer<void>();
  }
}

class _FakeNode {
  _FakeNode(this.name, this.type, this.now, this.all);

  final String name;
  final String type;
  final String now;
  final List<String> all;

  bool get isGroup =>
      const {'Selector', 'URLTest', 'Fallback', 'LoadBalance', 'Relay'}
          .contains(type);
}

_FakeNode _fakeNode(Map<String, dynamic> snapshot, String name) {
  final raw = snapshot[name];
  if (raw is Map) {
    return _FakeNode(
      name,
      raw['type']?.toString() ?? '',
      raw['now']?.toString() ?? '',
      [
        for (final item in (raw['all'] as List? ?? const []))
          item.toString(),
      ],
    );
  }
  return _FakeNode(name, '', '', const []);
}

bool _fakeTestable(_FakeNode node) {
  if (const {
    'Reject',
    'RejectDrop',
    'Pass',
    'PassRule',
    'Compatible',
    'Dummy',
    'Unknown',
  }.contains(node.type)) {
    return false;
  }
  return !const {'REJECT', 'REJECT-DROP', 'PASS'}.contains(
    node.name.toUpperCase(),
  );
}

(List<String>, List<String>) _fakePlan(
  Map<String, dynamic> snapshot,
  String groupName,
) {
  final leaves = <String>[];
  final groups = <String>[];
  final needed = <String>{};
  void addLeaf(String name) {
    if (!leaves.contains(name)) leaves.add(name);
  }

  void needGroup(String name) {
    if (!needed.add(name)) return;
    groups.add(name);
    final group = _fakeNode(snapshot, name);
    final members = [
      for (final raw in group.all)
        if (_fakeTestable(_fakeNode(snapshot, raw)))
          _fakeNode(snapshot, raw),
    ];
    if (group.type == 'LoadBalance') {
      for (final member in members) {
        if (member.isGroup) {
          needGroup(member.name);
        } else {
          addLeaf(member.name);
        }
      }
      return;
    }
    _FakeNode? selected;
    for (final member in members) {
      if (member.name == group.now) {
        selected = member;
        break;
      }
    }
    if (selected != null) {
      if (selected.isGroup) {
        needGroup(selected.name);
      } else {
        addLeaf(selected.name);
      }
      return;
    }
    for (final member in members) {
      if (member.isGroup) {
        needGroup(member.name);
      } else {
        addLeaf(member.name);
      }
    }
  }

  final root = _fakeNode(snapshot, groupName);
  for (final raw in root.all) {
    final member = _fakeNode(snapshot, raw);
    if (!_fakeTestable(member)) continue;
    if (member.isGroup) {
      needGroup(member.name);
    } else {
      addLeaf(member.name);
    }
  }
  return (leaves, groups);
}

class _Api extends MihomoApi {
  _Api() : super(baseUrl: 'http://127.0.0.1:5555', secret: '');

  final delayed = <String, Completer<int?>>{};
  final selected = <String>[];
  final probeJobs = <String, _FakeProbeJob>{};
  var _probeSeq = 0;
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
  Future<ProbeJobSnapshot> startProbe(
    String group, {
    String url = '',
    int timeout = 6000,
  }) {
    final (leaves, groups) = _fakePlan(snapshot, group);
    final id = 'job${++_probeSeq}';
    final job = _FakeProbeJob(id: id, leaves: leaves, groups: groups);
    probeJobs[id] = job;
    for (final name in leaves) {
      final completer = Completer<int?>();
      delayed[name] = completer;
      completer.future.then((value) {
        if (job.applied.add(name)) {
          job.results[name] = value;
          job.notify();
        }
      });
    }
    return Future.value(_probeSnapshot(job));
  }

  @override
  Future<ProbeJobSnapshot> getProbe(String id) async {
    final job = probeJobs[id]!;
    if (!job.done && !job.canceled) {
      await job.changed.future;
    }
    return _probeSnapshot(job);
  }

  @override
  Future<void> cancelProbe(String id) async {
    final job = probeJobs[id];
    if (job == null) return;
    job.canceled = true;
    job.notify();
  }

  ProbeJobSnapshot _probeSnapshot(_FakeProbeJob job) {
    final leaves = <ProbeLeafResult>[];
    for (final name in job.leaves) {
      if (!job.applied.contains(name)) {
        leaves.add(
          ProbeLeafResult(
            name: name,
            provider: '',
            kind: 'leaf',
            delay: 0,
            outcome: 'pending',
          ),
        );
        continue;
      }
      final value = job.results[name];
      final ok = value != null && value > 0;
      leaves.add(
        ProbeLeafResult(
          name: name,
          provider: '',
          kind: 'leaf',
          delay: ok ? value : 0,
          outcome: ok ? 'ok' : 'failed',
        ),
      );
    }
    final groupDelays = job.done ? _fakeGroupDelays(job) : const <String, int?>{};
    final groups = [
      for (final name in job.groups)
        ProbeGroupResult(name: name, delay: groupDelays[name]),
    ];
    return ProbeJobSnapshot(
      id: job.id,
      state: job.canceled ? 'canceled' : (job.done ? 'done' : 'running'),
      leaves: leaves,
      groups: groups,
    );
  }

  Map<String, int?> _fakeGroupDelays(_FakeProbeJob job) {
    final memo = <String, int?>{};
    int? leafDelay(String name) {
      if (!job.applied.contains(name)) return null;
      final value = job.results[name];
      return value != null && value > 0 ? value : 0;
    }

    int? groupDelay(String name, Set<String> stack) {
      if (memo.containsKey(name)) return memo[name];
      if (!stack.add(name)) return null;
      final group = _fakeNode(snapshot, name);
      final delays = <int>[];
      final resolved = <String, int?>{};
      for (final raw in group.all) {
        final member = _fakeNode(snapshot, raw);
        if (!_fakeTestable(member)) continue;
        final int? delay;
        if (member.isGroup) {
          delay = job.groups.contains(member.name)
              ? groupDelay(member.name, stack)
              : null;
        } else {
          delay = leafDelay(member.name);
        }
        if (delay != null) delays.add(delay);
        resolved[member.name] = delay;
      }
      stack.remove(name);
      int? result;
      if (group.type == 'LoadBalance') {
        final positive = [
          for (final delay in delays)
            if (delay > 0) delay,
        ];
        if (positive.isNotEmpty) {
          result =
              (positive.reduce((a, b) => a + b) / positive.length).round();
        } else if (delays.isNotEmpty) {
          result = 0;
        }
      } else {
        final selected = resolved[group.now];
        if (selected != null) {
          result = selected;
        } else {
          final positive = [
            for (final delay in delays)
              if (delay > 0) delay,
          ];
          if (positive.isNotEmpty) {
            result = positive.reduce((a, b) => a < b ? a : b);
          } else if (delays.isNotEmpty) {
            result = 0;
          }
        }
      }
      memo[name] = result;
      return result;
    }

    return {for (final name in job.groups) name: groupDelay(name, {})};
  }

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
  late int metadata;

  ProxyStore makeStore({
    SerialExecutor? operations,
    Future<void> Function()? onCatalogConflict,
  }) {
    final created = ProxyStore(
      operations: operations,
      apiProvider: () => api,
      modeProvider: () => 'rule',
      activeProfile: () => null,
      onChanged: () => metadata++,
      onToast: errors.add,
      onProxySelected: () => selections++,
      onCatalogConflict: onCatalogConflict,
    )..addListener(() => changes++);
    addTearDown(created.dispose);
    return created;
  }

  setUp(() async {
    api = _Api();
    changes = 0;
    selections = 0;
    errors = [];
    metadata = 0;
    store = makeStore();
    await store.fetch();
  });
  tearDown(() => api.close());

  test('the shell only needs loading and leaf count changes', () async {
    expect((changes, metadata), (1, 1));
    await store.fetch();
    expect((changes, metadata), (1, 1));
    api.snapshot['A'] = {'type': 'Vless', 'alive': false};
    await store.fetch();
    expect((changes, metadata), (2, 1));
    api.snapshot['G']['all'] = ['B', 'A'];
    await store.fetch();
    expect((changes, metadata), (3, 1));
    api.snapshot['unused'] = {'type': 'Trojan'};
    await store.fetch();
    expect((changes, metadata), (3, 2));
    api.snapshot['unused'] = {'type': 'Vmess'};
    await store.fetch();
    expect((changes, metadata), (3, 2));
    expect(store.outboundTypes[('', 'unused')], 'Vmess');
    store.invalidate();
    expect(store.loaded, isFalse);
    await store.fetch();
    expect(store.loaded, isTrue);
    expect((changes, metadata), (5, 3));
  });

  test('filters, sorting and tabs only notify the proxy list', () {
    store.setSearch('b');
    store.setSearch('b');
    store.toggleSort();
    store.selectGroup('other');
    expect((changes, metadata), (4, 1));
  });

  test('only a confirmed selection changes the active node', () async {
    api.selecting = Completer();
    final selection = store.selectNode('B');
    expect(store.pendingNode('G'), 'B');
    expect(store.currentGroup!.now, 'A');
    await Future<void>.delayed(Duration.zero);
    expect(api.selected, ['B']);
    expect(store.currentGroup!.now, 'A');
    expect(selections, 0);
    api.selecting!.complete();
    await selection;
    expect(store.currentGroup!.now, 'B');
    expect(store.pendingNode('G'), isNull);
    expect(selections, 1);
    expect((changes, metadata), (3, 1));
    api.snapshot['G']['now'] = 'B';
    await store.fetch();
    expect(changes, 4);
    await store.fetch();
    expect(changes, 4);
  });

  test('a rejected selection never presents the target as active', () async {
    final published = <String>[];
    store.addListener(() => published.add(store.currentGroup!.now));
    api.selecting = Completer();
    final choice = store.selectNode('B');
    await store.selectNode('B');
    await Future<void>.delayed(Duration.zero);
    expect(api.selected, ['B']);
    api.selecting!.completeError(ApiException('切换失败', statusCode: 400));
    await choice;
    expect(published, ['A', 'A']);
    expect(store.pendingNode('G'), isNull);
    expect(errors, ['切换失败']);
    expect(selections, 0);
    expect(metadata, 1);
  });

  for (final error in [
    ApiException.timeout(),
    ApiException('网络异常'),
    ApiException('网关超时', statusCode: 504),
  ]) {
    test(
      'unconfirmed write retires queued choices and checks the server ($error)',
      () async {
        final queue = SerialExecutor();
        final shared = makeStore(operations: queue);
        api.snapshot['G']['all'] = ['A', 'B', 'C'];
        await shared.fetch();
        api.selecting = Completer();
        api.polling = Completer();
        final first = shared.selectNode('B');
        final next = shared.selectNode('C');
        await Future<void>.delayed(Duration.zero);
        api.selecting!.completeError(error);
        await Future<void>.delayed(Duration.zero);
        expect(shared.ready, isFalse);
        expect(shared.currentGroup!.now, 'A');
        expect(shared.pendingNode('G'), isNull);
        expect(api.selected, ['B']);
        expect(errors.single, contains('正在核对当前节点'));
        // The read is still outstanding, but unrelated mutations may proceed.
        await queue.run(() async {}).timeout(const Duration(seconds: 2));
        api.snapshot['G']['now'] = 'B';
        api.polling!.complete(api.snapshot);
        await Future.wait([first, next]);
        expect(shared.ready, isTrue);
        expect(shared.currentGroup!.now, 'B');
        expect(api.selected, ['B']);
        expect(selections, 0);
      },
    );
  }

  test('failed reconciliation keeps the last selection read-only', () async {
    api.selecting = Completer();
    api.polling = Completer();
    final choice = store.selectNode('B');
    await Future<void>.delayed(Duration.zero);
    api.selecting!.completeError(ApiException.timeout());
    await Future<void>.delayed(Duration.zero);
    api.polling!.completeError(ApiException.timeout());
    await choice;
    expect(store.ready, isFalse);
    await store.selectNode('B');
    expect(api.selected, ['B']);
    api.polling = null;
    await store.fetch();
    expect(store.ready, isTrue);
    expect(store.currentGroup!.now, 'A');
  });

  test(
    'invalidation leaves an injected executor and its writes in order',
    () async {
      final queue = SerialExecutor();
      final gate = Completer<void>();
      final otherWrite = queue.run(() => gate.future);
      final shared = makeStore(operations: queue);
      await shared.fetch();
      final stale = shared.selectNode('B');
      shared.invalidate(keepSnapshot: true);
      expect(shared.pendingNode('G'), isNull);
      await shared.fetch();
      final next = shared.selectNode('B');
      await Future<void>.delayed(Duration.zero);
      expect(api.selected, isEmpty);
      gate.complete();
      await Future.wait([otherWrite, stale, next]);
      expect(api.selected, ['B']);
      expect(shared.currentGroup!.now, 'B');
      expect(shared.pendingNode('G'), isNull);
    },
  );

  test('catalog conflict releases the shared queue before resync', () async {
    final queue = SerialExecutor();
    var synced = false;
    final shared = makeStore(
      operations: queue,
      onCatalogConflict: () => queue.run(() async {
        synced = true;
      }),
    );
    await shared.fetch();
    api.selecting = Completer();
    final choice = shared.selectNode('B', revision: 'before');
    final queued = shared.selectNode('A', revision: 'before');
    await Future<void>.delayed(Duration.zero);
    api.selecting!.completeError(ApiException('配置已更新', statusCode: 409));
    await Future.wait([choice, queued]).timeout(const Duration(seconds: 2));
    expect(api.selected, ['B']);
    expect(errors, ['配置已更新']);
    expect(synced, isTrue);
    expect(shared.ready, isTrue);
    expect(shared.pendingNode('G'), isNull);
    expect(shared.currentGroup!.now, 'A');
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
    expect(store.ready, isFalse);
    expect(store.selectionUnavailable(group!), isNotNull);
    expect(store.leafNodeCount, 2);
    expect(store.loaded, isTrue);
    await store.selectNode('B');
    await store.testLatency();
    expect(api.selected, isEmpty);
    expect(api.delayed, isEmpty);
    final before = changes;
    await store.fetch();
    expect(changes, before + 1);
    expect(store.ready, isTrue);
    expect(store.selectionUnavailable(group), isNull);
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
      final a = store.latencyResult('A')!;
      final b = store.latencyResult('B')!;
      expect(store.latencyResult('B'), same(b));
      expect(store.latencyResult('unknown'), isNull);
      api.delayed['B']!.complete(26);
      await Future<void>.delayed(Duration.zero);
      expect(store.currentGroup!.nodes.last.delay, 26);
      expect(store.groups.last.nodes.first.delay, 26);
      expect(store.currentGroup!.nodes.first.delay, isNull);
      expect(store.testingLatency, isTrue);
      expect(store.isLatencyPending('A'), isTrue);
      expect(store.isLatencyPending('B'), isFalse);
      expect(a.value, isNull);
      expect(b.value?.delay, 26);
      expect((changes, metadata), (2, 1));
      api.delayed['A']!.complete(null);
      await test;
      api.polling!.complete(api.snapshot);
      await fetch;
      expect(store.testingLatency, isFalse);
      expect(store.currentGroup!.nodes.map((n) => n.delay), [0, 26]);
      expect(a.value?.delay, 0);
      expect((changes, metadata), (3, 1));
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
      expect(changes, 4);
      await store.fetch();
      expect(changes, 4);
      expect(errors, isEmpty);
    },
  );

  test('non-selectable groups explain on tap', () async {
    api.snapshot['G']['type'] = 'URLTest';
    await store.fetch();
    await store.selectNode('B');
    expect(errors, ['自动测速分组由内核切换']);
    expect(api.selected, isEmpty);
  });

  test('nested groups probe their selected leaf', () async {
    api.snapshot['H'] = {
      'type': 'Selector',
      'all': ['B'],
      'now': 'B',
    };
    api.snapshot['G']['all'] = ['H', 'A'];
    await store.fetch();
    final test = store.testLatency();
    await Future<void>.delayed(Duration.zero);
    expect(store.isLatencyPending('H'), isTrue);
    expect(store.isLatencyPending('A'), isTrue);
    expect(store.isLatencyPending('B'), isTrue);
    expect(api.delayed.keys, unorderedEquals(['A', 'B']));
    api.delayed['B']!.complete(18);
    api.delayed['A']!.complete(30);
    await test;
    expect(store.currentGroup!.nodes.map((n) => n.delay), [18, 30]);
    expect(errors, isEmpty);
  });

  test('nested groups probe their selected member', () async {
    api.snapshot['C'] = {'type': 'Vmess'};
    api.snapshot['H'] = {
      'type': 'URLTest',
      'all': ['B', 'C'],
      'now': 'C',
    };
    api.snapshot['G']['all'] = ['H'];
    await store.fetch();
    final test = store.testLatency();
    expect(store.isLatencyPending('H'), isTrue);
    expect(api.delayed.keys, unorderedEquals(['C']));
    api.delayed['C']!.complete(20);
    await test;
    expect(store.currentGroup!.nodes.single.delay, 20);
    expect(errors, isEmpty);
  });

  test('nested load-balance groups average member latency', () async {
    api.snapshot['C'] = {'type': 'Vmess'};
    api.snapshot['H'] = {
      'type': 'LoadBalance',
      'all': ['B', 'C'],
      'now': '',
    };
    api.snapshot['G']['all'] = ['H'];
    await store.fetch();
    final test = store.testLatency();
    expect(api.delayed.keys, unorderedEquals(['B', 'C']));
    api.delayed['B']!.complete(20);
    api.delayed['C']!.complete(40);
    await test;
    expect(store.currentGroup!.nodes.single.delay, 30);
    expect(errors, isEmpty);
  });

  test('group probe results survive polls until the selection changes', () async {
    api.snapshot['H'] = {
      'type': 'Selector',
      'all': ['B'],
      'now': 'B',
    };
    api.snapshot['G']['all'] = ['H', 'A'];
    await store.fetch();
    final test = store.testLatency();
    api.delayed['B']!.complete(18);
    api.delayed['A']!.complete(30);
    await test;
    expect(store.currentGroup!.nodes.first.delay, 18);
    await store.fetch();
    expect(store.currentGroup!.nodes.first.delay, 18);
    api.snapshot['H']['now'] = 'A';
    api.snapshot['H']['all'] = ['B', 'A'];
    await store.fetch();
    expect(store.currentGroup!.nodes.first.delay, isNull);
  });

  test('selection during a latency test keeps the probe results', () async {
    final test = store.testLatency();
    await Future<void>.delayed(Duration.zero);
    await store.selectNode('B');
    api.delayed['A']!.complete(12);
    api.delayed['B']!.complete(24);
    await test;
    expect(store.currentGroup!.now, 'B');
    expect(store.currentGroup!.nodes.map((n) => n.delay), [12, 24]);
    expect(errors, isEmpty);
  });

  test('pausing cancels the active probe job', () async {
    final test = store.testLatency();
    await Future<void>.delayed(Duration.zero);
    final job = api.probeJobs.values.single;
    store.pause();
    await Future<void>.delayed(Duration.zero);
    expect(job.canceled, isTrue);
    api.delayed['A']!.complete(10);
    api.delayed['B']!.complete(20);
    await test;
    expect(store.testingLatency, isFalse);
  });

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
      final observed = <(String, String?)>[];
      store.addListener(
        () => observed.add((store.currentGroup!.now, store.pendingNode('G'))),
      );
      final first = store.selectNode('B');
      final second = store.selectNode('A');
      await Future<void>.delayed(Duration.zero);
      expect(api.selected, ['B']);
      expect(store.currentGroup!.now, 'A');
      expect(store.pendingNode('G'), 'A');
      api.polling!.complete(api.snapshot);
      await fetch;
      expect(store.currentGroup!.now, 'A');
      api.selecting!.complete();
      await Future.wait([first, second]);
      expect(api.selected, ['B', 'A']);
      expect(observed, [('A', 'B'), ('A', 'A'), ('B', 'A'), ('A', null)]);
      expect(store.currentGroup!.now, 'A');
      expect(selections, 2);
      expect(errors, isEmpty);
    },
  );
}
