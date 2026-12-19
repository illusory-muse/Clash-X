import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';
import '../../domain/proxy_parser.dart';

class ProxyStore {
  ProxyStore({
    required MihomoApi? Function() apiProvider,
    required bool Function() runningProvider,
    required String Function() modeProvider,
    required String? Function() activeRawYamlProvider,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    required String Function(Object error) describeError,
    VoidCallback? onProxySelected,
  }) : _apiProvider = apiProvider,
       _runningProvider = runningProvider,
       _modeProvider = modeProvider,
       _activeRawYamlProvider = activeRawYamlProvider,
       _onChanged = onChanged,
       _onToast = onToast,
       _describeError = describeError,
       _onProxySelected = onProxySelected;

  final MihomoApi? Function() _apiProvider;
  final bool Function() _runningProvider;
  final String Function() _modeProvider;
  final String? Function() _activeRawYamlProvider;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final String Function(Object error) _describeError;
  final VoidCallback? _onProxySelected;

  Map<String, ProxyEntry> _raw = {};
  List<ProxyGroup> groups = [];
  String activeGroup = '';
  String search = '';
  bool sortLatency = false;
  bool testingLatency = false;
  final Set<String> _pendingLatency = {};
  bool _fetching = false;
  String _signature = '';

  int get leafNodeCount => countLeafNodes(_raw);

  bool isLatencyPending(String nodeName) => _pendingLatency.contains(nodeName);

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
    if (api == null || _fetching) return;
    _fetching = true;
    try {
      final results = await Future.wait([
        api.getProxies(),
        api.getProviderProxies(),
      ]);
      apply(
        Map<String, dynamic>.from(results[0]),
        Map<String, dynamic>.from(results[1]),
      );
      final signature = groups
          .map(
            (g) =>
                '${g.name}:${g.type}:${g.now}:${g.nodes.map((n) => '${n.name}/${n.type}/${n.providerName}/${n.delay}/${n.alive}').join(',')}',
          )
          .join('|');
      if (signature != _signature) {
        _signature = signature;
        _onChanged();
      }
    } catch (e) {
      if (!silent) _onToast(_describeError(e));
    } finally {
      _fetching = false;
    }
  }

  void apply(
    Map<String, dynamic> raw, [
    Map<String, dynamic> providers = const {},
  ]) {
    final parsed = parseProxies(raw, providers, _profileGroupOrder());
    _raw = parsed.entries;
    groups = parsed.groups;
    final visible = visibleGroups;
    if (visible.isEmpty) {
      activeGroup = '';
      return;
    }
    if (!visible.any((g) => g.name == activeGroup)) {
      final hasGlobal = visible.any((g) => g.name == 'GLOBAL');
      activeGroup = _modeProvider() == 'global' && hasGlobal
          ? 'GLOBAL'
          : visible.first.name;
    }
  }

  void syncActiveGroupForMode() {
    final visible = visibleGroups;
    if (visible.isEmpty) {
      activeGroup = '';
      return;
    }
    if (_modeProvider() == 'global' &&
        visible.any((g) => g.name == 'GLOBAL')) {
      activeGroup = 'GLOBAL';
      return;
    }
    if (!visible.any((g) => g.name == activeGroup)) {
      activeGroup = visible.first.name;
    }
  }

  List<String> _profileGroupOrder() {
    final rawYaml = _activeRawYamlProvider();
    if (rawYaml == null) return [];
    try {
      final doc = loadYaml(rawYaml);
      if (doc is Map) {
        final list = doc['proxy-groups'];
        if (list is List) {
          return list
              .whereType<Map>()
              .map((e) => e['name']?.toString() ?? '')
              .where((e) => e.isNotEmpty)
              .toList();
        }
      }
    } catch (_) {}
    return [];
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
    if (!_runningProvider() || api == null || group == null) {
      _onToast('内核未运行');
      return;
    }
    if (!group.canSelect) {
      _onToast('「${group.name}」是${group.displayType}分组，无法手动切换');
      return;
    }
    final previous = group.now;
    if (previous == nodeName) return;
    groups = groups
        .map(
          (g) => g.name == group.name
              ? ProxyGroup(
                  name: g.name,
                  type: g.type,
                  now: nodeName,
                  all: g.all,
                  nodes: g.nodes,
                )
              : g,
        )
        .toList();
    _onChanged();
    try {
      await api.selectProxy(group.name, nodeName);
      _onProxySelected?.call();
    } catch (e) {
      groups = groups
          .map(
            (g) => g.name == group.name
                ? ProxyGroup(
                    name: g.name,
                    type: g.type,
                    now: previous,
                    all: g.all,
                    nodes: g.nodes,
                  )
                : g,
          )
          .toList();
      _onChanged();
      _onToast(_describeError(e));
    }
  }

  Future<void> testLatency() async {
    final api = _apiProvider();
    final group = currentGroup;
    if (!_runningProvider() || api == null) {
      _onToast('请先启动内核');
      return;
    }
    if (testingLatency) return;
    if (group == null) {
      _onToast('当前没有可测试的分组');
      return;
    }
    final targets = group.nodes.where(isLatencyTestable).toList();
    if (targets.isEmpty) {
      _onToast('当前分组没有可测速的节点');
      return;
    }
    _pendingLatency
      ..clear()
      ..addAll(targets.map((n) => n.name));
    testingLatency = true;
    _onChanged();
    final groupName = group.name;
    var cursor = 0;

    void applyDelay(String nodeName, int delay) {
      groups = groups.map((g) {
        if (g.name != groupName) return g;
        final nodes = g.nodes.map((n) {
          if (n.name != nodeName) return n;
          return ProxyEntry(
            name: n.name,
            type: n.type,
            now: n.now,
            all: n.all,
            delay: delay,
            alive: delay > 0,
            history: [...n.history, delay],
            providerName: n.providerName,
          );
        }).toList();
        return ProxyGroup(
          name: g.name,
          type: g.type,
          now: g.now,
          all: g.all,
          nodes: nodes,
        );
      }).toList();
      _pendingLatency.remove(nodeName);
      _onChanged();
    }

    Future<void> worker() async {
      while (true) {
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
        applyDelay(node.name, delay);
      }
    }

    try {
      final workers = List.generate(min(6, targets.length), (_) => worker());
      await Future.wait(workers);
    } finally {
      _pendingLatency.clear();
      testingLatency = false;
      _onChanged();
    }
  }

  void clearGroups() {
    groups = [];
    _raw = {};
    _signature = '';
  }
}
