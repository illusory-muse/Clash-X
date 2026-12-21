import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';
import '../../domain/proxy_parser.dart';
import '../../utils/format.dart';
import '../serial_executor.dart';

class ProxyStore {
  ProxyStore({
    required MihomoApi? Function() apiProvider,
    required String Function() modeProvider,
    required Profile? Function() activeProfile,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    VoidCallback? onProxySelected,
  }) : _apiProvider = apiProvider,
       _modeProvider = modeProvider,
       _activeProfile = activeProfile,
       _onChanged = onChanged,
       _onToast = onToast,
       _onProxySelected = onProxySelected;

  final MihomoApi? Function() _apiProvider;
  final String Function() _modeProvider;
  final Profile? Function() _activeProfile;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final VoidCallback? _onProxySelected;

  int _leafNodeCount = 0;
  OutboundTypes outboundTypes = const {};
  List<ProxyGroup> groups = [];
  String activeGroup = '';
  String search = '';
  bool sortLatency = false;
  bool testingLatency = false;
  final Set<String> _pendingLatency = {};
  String? _testingNode;
  int _epoch = 0;
  int _revision = 0;
  bool _fetching = false;
  String _signature = '';

  SerialExecutor _selections = SerialExecutor();
  bool _selecting = false;

  int get leafNodeCount => _leafNodeCount;

  bool isLatencyPending(String nodeName) =>
      _pendingLatency.contains(nodeName) || _testingNode == nodeName;

  List<ProxyGroup> get visibleGroups {
    final showGlobal = _modeProvider() == 'global';
    return [
      if (showGlobal)
        for (final g in groups)
          if (g.name == 'GLOBAL') g,
      for (final g in groups)
        if (g.name != 'GLOBAL') g,
    ];
  }

  ProxyGroup? get currentGroup {
    final list = visibleGroups;
    if (list.isEmpty) return null;
    return list.firstWhere(
      (g) => g.name == activeGroup,
      orElse: () => list.first,
    );
  }

  Future<void> fetch({bool silent = false}) async {
    final api = _apiProvider();
    if (api == null || _fetching || _selecting || testingLatency) return;
    final epoch = _epoch;
    final revision = _revision;
    _fetching = true;
    try {
      final results = await Future.wait([
        api.getProxies(),
        api.getProviderProxies(),
      ]);
      if (epoch != _epoch || revision != _revision) return;
      final previousCount = _leafNodeCount;
      _apply(results[0], results[1]);
      final signature = groups
          .map(
            (g) =>
                '${g.name}:${g.type}:${g.now}:${g.nodes.map((n) => '${n.name}/${n.type}/${n.providerName}/${n.delay}/${n.alive}').join(',')}',
          )
          .join('|');
      if (_leafNodeCount != previousCount || signature != _signature) {
        _signature = signature;
        _onChanged();
      }
    } catch (e) {
      if (epoch == _epoch && !silent) _onToast(errorText(e));
    } finally {
      if (epoch == _epoch) _fetching = false;
    }
  }

  void _apply(Map<String, dynamic> raw, Map<String, dynamic> providers) {
    final parsed = parseProxies(
      raw,
      providers,
      _activeProfile()?.groupOrder ?? const [],
    );
    _leafNodeCount = parsed.leafNodeCount;
    outboundTypes = parsed.outboundTypes;
    groups = parsed.groups;
    activeGroup = currentGroup?.name ?? '';
  }

  void syncActiveGroupForMode() {
    if (_modeProvider() == 'global') activeGroup = 'GLOBAL';
    activeGroup = currentGroup?.name ?? '';
  }

  void selectGroup(String name) {
    if (activeGroup == name) return;
    activeGroup = name;
    _onChanged();
  }

  void setSearch(String value) {
    search = value;
    _onChanged();
  }

  void toggleSort() {
    sortLatency = !sortLatency;
    _onChanged();
  }

  Future<void> selectNode(String nodeName) async {
    final api = _apiProvider();
    final group = currentGroup;
    if (api == null || group == null) {
      _onToast('内核未运行');
      return;
    }
    if (!group.canSelect) {
      _onToast('「${group.name}」是${group.displayType}分组，无法手动切换');
      return;
    }
    final epoch = _epoch;
    await _selections.run(() async {
      if (epoch != _epoch) return;
      final index = groups.indexWhere((g) => g.name == group.name);
      if (index < 0) return;
      final previous = groups[index].now;
      if (previous == nodeName) return;
      _revision++;
      _selecting = true;
      _signature = '';
      _setSelection(index, nodeName);
      try {
        await api.selectProxy(group.name, nodeName);
        if (epoch == _epoch) _onProxySelected?.call();
      } catch (e) {
        if (epoch != _epoch) return;
        _setSelection(index, previous);
        _onToast(errorText(e));
      } finally {
        if (epoch == _epoch) _selecting = false;
      }
    });
  }

  void _setSelection(int index, String name) {
    groups = List.of(groups)..[index] = groups[index].withSelection(name);
    _onChanged();
  }

  Future<void> testLatency() async {
    final api = _apiProvider();
    final group = currentGroup;
    if (api == null) {
      _onToast('请先启动内核');
      return;
    }
    if (testingLatency || _testingNode != null) return;
    if (group == null) {
      _onToast('当前没有可测试的分组');
      return;
    }
    final byName = {
      for (final node in group.nodes.where(isLatencyTestable)) node.name: node,
    };
    if (byName.isEmpty) {
      _onToast('当前分组没有可测速的节点');
      return;
    }
    final targets = byName.values.toList();
    final epoch = _epoch;
    _revision++;
    _signature = '';
    _pendingLatency.addAll(byName.keys);
    testingLatency = true;
    // Index once per batch. A node can occur in several groups, including GLOBAL.
    final slots = <String, List<(List<ProxyEntry>, int)>>{};
    for (final g in groups) {
      for (final (index, node) in g.nodes.indexed) {
        if (byName.containsKey(node.name)) {
          (slots[node.name] ??= []).add((g.nodes, index));
        }
      }
    }
    _onChanged();
    var cursor = 0;

    Future<void> worker() async {
      while (epoch == _epoch) {
        final idx = cursor++;
        if (idx >= targets.length) break;
        final node = targets[idx];
        int delay = 0;
        try {
          delay =
              (node.hasProvider
                  ? await api.getProviderDelay(node.providerName, node.name)
                  : await api.getDelay(node.name)) ??
              0;
        } catch (_) {
          delay = 0;
        }
        if (epoch != _epoch) return;
        final result = node.withDelay(delay);
        for (final (nodes, index) in slots[node.name]!) {
          nodes[index] = result;
        }
        _pendingLatency.remove(node.name);
        _onChanged();
      }
    }

    try {
      final workers = List.generate(min(6, targets.length), (_) => worker());
      await Future.wait(workers);
    } finally {
      if (epoch == _epoch) {
        _pendingLatency.clear();
        testingLatency = false;
        _onChanged();
      }
    }
  }

  Future<void> testNodeLatency(String nodeName) async {
    if (testingLatency || _testingNode != null) return;
    final api = _apiProvider();
    if (api == null) {
      _onToast('请先启动内核');
      return;
    }
    ProxyEntry? node;
    for (final candidate in currentGroup?.nodes ?? const <ProxyEntry>[]) {
      if (candidate.name == nodeName) {
        node = candidate;
        break;
      }
    }
    if (node == null || !isLatencyTestable(node)) return;
    final epoch = _epoch;
    _revision++;
    _signature = '';
    _testingNode = nodeName;
    _onChanged();
    try {
      int delay = 0;
      try {
        delay =
            (node.hasProvider
                ? await api.getProviderDelay(node.providerName, node.name)
                : await api.getDelay(node.name)) ??
            0;
      } catch (_) {
        delay = 0;
      }
      if (epoch != _epoch) return;
      final result = node.withDelay(delay);
      for (final group in groups) {
        for (final (index, entry) in group.nodes.indexed) {
          if (entry.name == nodeName) group.nodes[index] = result;
        }
      }
    } finally {
      if (epoch == _epoch) {
        _testingNode = null;
        _onChanged();
      }
    }
  }

  void invalidate() {
    _epoch++;
    _signature = '';
    _selections = SerialExecutor();
    _selecting = false;
    _fetching = false;
    outboundTypes = const {};
    _pendingLatency.clear();
    _testingNode = null;
    testingLatency = false;
  }

  void clearGroups() {
    groups = [];
    outboundTypes = const {};
    _leafNodeCount = 0;
    _signature = '';
  }
}
