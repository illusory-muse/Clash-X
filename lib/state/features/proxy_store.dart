import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';
import '../../domain/proxy_parser.dart';
import '../../utils/format.dart';
import '../../utils/serial_executor.dart';

/// Read-only state for the proxy page. Only metadata shared by other pages
/// needs the controller's application-wide notification.
abstract interface class ProxyListState implements Listenable {
  bool get ready;
  String? selectionUnavailable(ProxyGroup group);
  String? pendingNode(String groupName);
  ValueListenable<ProxyEntry?>? latencyResult(String nodeName);
}

class ProxyStore extends ChangeNotifier implements ProxyListState {
  ProxyStore({
    required MihomoApi? Function() apiProvider,
    required String Function() modeProvider,
    required Profile? Function() activeProfile,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    SerialExecutor? operations,
    VoidCallback? onProxySelected,
    Future<void> Function()? onCatalogConflict,
  }) : _apiProvider = apiProvider,
       _modeProvider = modeProvider,
       _activeProfile = activeProfile,
       _onChanged = onChanged,
       _onToast = onToast,
       _operations = operations ?? SerialExecutor(),
       _ownsOperations = operations == null,
       _onProxySelected = onProxySelected,
       _onCatalogConflict = onCatalogConflict;

  final MihomoApi? Function() _apiProvider;
  final String Function() _modeProvider;
  final Profile? Function() _activeProfile;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final VoidCallback? _onProxySelected;
  final Future<void> Function()? _onCatalogConflict;

  int _leafNodeCount = 0;
  // A selection or delay batch advances _revision. Always publish the first
  // authoritative poll after a local change, even if the values agree.
  int? _lastPollRevision;
  MihomoApi? _snapshotApi;
  Profile? _profile;
  OutboundTypes outboundTypes = const {};
  List<ProxyGroup> groups = [];
  String activeGroup = '';
  String search = '';
  bool sortLatency = false;
  // A notifier is allocated only for a node that becomes visible in this batch.
  final _pendingLatency = <String, ValueNotifier<ProxyEntry?>?>{};
  final _groupProbes = <String, ({String selection, int delay})>{};
  final _pendingSelections = <String, ({int request, String node})>{};
  int _readEpoch = 0;
  int _selectionEpoch = 0;
  int _revision = 0;
  bool _fetching = false;

  SerialExecutor _operations;
  final bool _ownsOperations;

  @override
  bool get ready =>
      _snapshotApi != null && identical(_snapshotApi, _apiProvider());

  @override
  String? selectionUnavailable(ProxyGroup group) {
    if (!group.canSelect) return '${group.displayType}分组由内核切换';
    if (_apiProvider() == null) return '内核暂不可用，当前节点仅供查看';
    if (!ready) return '正在同步节点列表，暂时无法切换';
    return null;
  }

  @override
  String? pendingNode(String groupName) => _pendingSelections[groupName]?.node;

  @override
  ValueListenable<ProxyEntry?>? latencyResult(String nodeName) {
    if (!isLatencyPending(nodeName)) return null;
    return _pendingLatency[nodeName] ??= ValueNotifier<ProxyEntry?>(null);
  }

  int get leafNodeCount => _leafNodeCount;
  bool get loaded => _lastPollRevision != null;
  bool get testingLatency => _pendingLatency.isNotEmpty;
  bool isLatencyPending(String name) => _pendingLatency.containsKey(name);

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

  String _selectionKey(String name, Map<String, ProxyGroup> groupMap) {
    final chain = <String>[];
    final visited = <String>{};
    var current = name;
    while (current.isNotEmpty && visited.add(current)) {
      chain.add(current);
      final group = groupMap[current];
      if (group == null || group.type == 'LoadBalance') break;
      final next = group.now;
      if (next.isEmpty || next == current) break;
      current = next;
    }
    return chain.join('\u0000');
  }

  ProxyEntry _copyGroupEntry(ProxyEntry node, int? delay) => ProxyEntry(
    name: node.name,
    type: node.type,
    now: node.now,
    all: node.all,
    delay: delay,
    alive: delay == null ? node.alive : delay > 0,
    providerName: node.providerName,
  );

  List<ProxyGroup> _applyCachedGroupProbes(List<ProxyGroup> source) {
    final groupMap = {for (final g in source) g.name: g};
    _groupProbes.removeWhere((name, probe) {
      final group = groupMap[name];
      return group == null || probe.selection != _selectionKey(name, groupMap);
    });
    return [
      for (final group in source)
        ProxyGroup(
          name: group.name,
          type: group.type,
          now: group.now,
          nodes: [
            for (final node in group.nodes)
              node.isGroup
                  ? _copyGroupEntry(node, _groupProbes[node.name]?.delay)
                  : node,
          ],
        ),
    ];
  }

  Future<void> fetch({bool silent = false}) async {
    final api = _apiProvider();
    if (api == null ||
        _fetching ||
        _pendingSelections.isNotEmpty ||
        testingLatency) {
      return;
    }
    _profile = _activeProfile();
    final epoch = _readEpoch;
    final revision = _revision;
    _fetching = true;
    try {
      final results = await Future.wait([
        api.getProxies(),
        api.getProviderProxies(),
      ]);
      if (epoch != _readEpoch ||
          revision != _revision ||
          !identical(api, _apiProvider())) {
        return;
      }
      final parsed = parseProxies(
        results[0],
        results[1],
        _profile?.groupOrder ?? const [],
      );
      final nextGroups = _applyCachedGroupProbes(parsed.groups);
      final count = parsed.leafNodeCount;
      final metadataChanged = !loaded || count != _leafNodeCount;
      final changed =
          !identical(_snapshotApi, api) ||
          _lastPollRevision != revision ||
          !_sameGroups(nextGroups);
      _lastPollRevision = revision;
      _snapshotApi = api;
      _leafNodeCount = count;
      outboundTypes = parsed.outboundTypes;
      groups = nextGroups;
      activeGroup = currentGroup?.name ?? '';
      if (changed) notifyListeners();
      if (metadataChanged) _onChanged();
    } catch (e) {
      if (epoch == _readEpoch && !silent) _onToast(errorText(e));
    } finally {
      if (epoch == _readEpoch) _fetching = false;
    }
  }

  bool _sameGroups(List<ProxyGroup> next) {
    if (groups.length != next.length) return false;
    for (var i = 0; i < groups.length; i++) {
      final a = groups[i];
      final b = next[i];
      if (a.name != b.name ||
          a.type != b.type ||
          a.now != b.now ||
          a.nodes.length != b.nodes.length) {
        return false;
      }
      for (var j = 0; j < a.nodes.length; j++) {
        final left = a.nodes[j];
        final right = b.nodes[j];
        if (left.name != right.name ||
            left.type != right.type ||
            left.providerName != right.providerName ||
            left.delay != right.delay ||
            left.alive != right.alive) {
          return false;
        }
      }
    }
    return true;
  }

  void syncActiveGroupForMode() {
    if (_modeProvider() == 'global') activeGroup = 'GLOBAL';
    activeGroup = currentGroup?.name ?? '';
  }

  void selectGroup(String name) {
    if (activeGroup == name) return;
    activeGroup = name;
    notifyListeners();
  }

  void setSearch(String value) {
    if (search == value) return;
    search = value;
    notifyListeners();
  }

  void toggleSort() {
    sortLatency = !sortLatency;
    notifyListeners();
  }

  Future<void> selectNode(String nodeName, {String? revision}) async {
    final api = _apiProvider();
    final group = currentGroup;
    if (group == null || !group.nodes.any((node) => node.name == nodeName)) {
      _onToast('节点列表已变化，请刷新后重试');
      return;
    }
    final reason = selectionUnavailable(group);
    if (reason != null) {
      _onToast(reason);
      return;
    }
    if (api == null) return;
    // A second click can choose the original node while the first request
    // is still pending. Show the latest intent, keep now server-confirmed.
    final name = group.name;
    if ((pendingNode(name) ?? group.now) == nodeName) return;
    final epoch = _selectionEpoch;
    final request = ++_revision;
    _pendingSelections[name] = (request: request, node: nodeName);
    notifyListeners();

    int? refreshEpoch;
    var catalogConflict = false;
    await _operations.run(() async {
      if (epoch != _selectionEpoch) return;
      try {
        if (!identical(api, _apiProvider()) || !identical(api, _snapshotApi)) {
          return;
        }
        final index = groups.indexWhere((g) => g.name == name);
        if (index < 0 ||
            !groups[index].canSelect ||
            groups[index].now == nodeName ||
            !groups[index].nodes.any((node) => node.name == nodeName)) {
          return;
        }
        await api.selectProxy(name, nodeName, revision: revision);
        if (epoch != _selectionEpoch) return;
        final updated = List.of(groups)
          ..[index] = groups[index].withSelection(nodeName);
        groups = _applyCachedGroupProbes(updated);
        _onProxySelected?.call();
      } catch (e) {
        if (epoch != _selectionEpoch) return;
        final status = e is ApiException ? e.statusCode : null;
        catalogConflict = revision != null && status == 409;
        // A lost response may hide a successful write. Retire queued clicks
        // and confirm the server's selection before accepting another one.
        final uncertain = status == null || status == 408 || status >= 500;
        if (catalogConflict || uncertain) {
          invalidate(keepSnapshot: true);
          refreshEpoch = _selectionEpoch;
        }
        _onToast(uncertain ? '${errorText(e)}，正在核对当前节点' : errorText(e));
      } finally {
        if (epoch == _selectionEpoch) {
          if (_pendingSelections[name]?.request == request) {
            _pendingSelections.remove(name);
          }
          notifyListeners();
        }
      }
    });
    // Catalog synchronization can itself enqueue a write. Never await it from
    // inside the shared executor, and don't refresh a replacement session.
    if (refreshEpoch == _selectionEpoch) {
      if (catalogConflict) await _onCatalogConflict?.call();
      if (refreshEpoch == _selectionEpoch) await fetch(silent: true);
    }
  }

  Future<void> testLatency() async {
    final api = _apiProvider();
    final group = currentGroup;
    if (api == null) {
      _onToast('请先启动内核');
      return;
    }
    if (testingLatency) return;
    if (group == null || !identical(api, _snapshotApi)) {
      _onToast('当前没有可测试的分组');
      return;
    }
    final groupMap = {for (final g in groups) g.name: g};
    final leafTargets = <String, ProxyEntry>{};
    final groupEntries = <String, ProxyEntry>{};
    final neededGroups = <String>{};

    void addLeaf(ProxyEntry leaf) {
      if (!isLatencyTestable(leaf)) return;
      leafTargets.putIfAbsent(leaf.name, () => leaf);
    }

    void needGroup(String name, ProxyEntry entry) {
      if (!neededGroups.add(name)) return;
      groupEntries.putIfAbsent(name, () => entry);
      final nested = groupMap[name];
      if (nested == null) return;
      if (nested.type == 'LoadBalance') {
        for (final child in nested.nodes) {
          if (!isLatencyTestable(child)) continue;
          if (child.isGroup) {
            needGroup(child.name, child);
          } else {
            addLeaf(child);
          }
        }
        return;
      }
      ProxyEntry? selected;
      for (final child in nested.nodes) {
        if (child.name == nested.now) {
          selected = child;
          break;
        }
      }
      if (selected != null && isLatencyTestable(selected)) {
        if (selected.isGroup) {
          needGroup(selected.name, selected);
        } else {
          addLeaf(selected);
        }
        return;
      }
      for (final child in nested.nodes) {
        if (!isLatencyTestable(child)) continue;
        if (child.isGroup) {
          needGroup(child.name, child);
        } else {
          addLeaf(child);
        }
      }
    }

    for (final node in group.nodes) {
      if (!isLatencyTestable(node)) continue;
      if (node.isGroup) {
        needGroup(node.name, node);
      } else {
        addLeaf(node);
      }
    }
    if (leafTargets.isEmpty) {
      _onToast('当前分组没有可测速的节点');
      return;
    }
    final targets = leafTargets.values.toList();
    final pendingNames = {...leafTargets.keys, ...groupEntries.keys};
    final epoch = _readEpoch;
    _revision++;
    for (final name in pendingNames) {
      _pendingLatency[name] = null;
    }
    // Index once per batch. A node can occur in several groups, including GLOBAL.
    final slots = <String, List<(List<ProxyEntry>, int)>>{};
    for (final g in groups) {
      for (final (index, node) in g.nodes.indexed) {
        if (pendingNames.contains(node.name)) {
          (slots[node.name] ??= []).add((g.nodes, index));
        }
      }
    }
    notifyListeners();
    var cursor = 0;
    final leafDelays = <String, int>{};

    Future<void> worker() async {
      while (epoch == _readEpoch) {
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
        if (epoch != _readEpoch) return;
        leafDelays[node.name] = delay;
        final result = node.withDelay(delay);
        for (final (nodes, index) in slots[node.name]!) {
          nodes[index] = result;
        }
        _pendingLatency.remove(node.name)?.value = result;
      }
    }

    final memo = <String, int?>{};
    int? groupDelay(String name, Set<String> stack) {
      if (memo.containsKey(name)) return memo[name];
      final nested = groupMap[name];
      if (nested == null || !stack.add(name)) return null;
      int? childDelay(ProxyEntry child) {
        if (!isLatencyTestable(child)) return null;
        if (!child.isGroup) return leafDelays[child.name] ?? child.delay;
        return groupDelay(child.name, stack);
      }

      int? result;
      if (nested.type == 'LoadBalance') {
        final delays = <int>[];
        for (final child in nested.nodes) {
          final delay = childDelay(child);
          if (delay != null) delays.add(delay);
        }
        final positive = [
          for (final delay in delays)
            if (delay > 0) delay,
        ];
        if (positive.isNotEmpty) {
          result = (positive.reduce((a, b) => a + b) / positive.length)
              .round();
        } else if (delays.isNotEmpty) {
          result = 0;
        }
      } else {
        for (final child in nested.nodes) {
          if (child.name == nested.now) {
            result = childDelay(child);
            break;
          }
        }
        if (result == null) {
          final positive = <int>[];
          var failed = false;
          for (final child in nested.nodes) {
            final delay = childDelay(child);
            if (delay == null) continue;
            if (delay > 0) {
              positive.add(delay);
            } else {
              failed = true;
            }
          }
          if (positive.isNotEmpty) {
            result = positive.reduce(min);
          } else if (failed) {
            result = 0;
          }
        }
      }
      stack.remove(name);
      memo[name] = result;
      return result;
    }

    try {
      final workers = List.generate(min(6, targets.length), (_) => worker());
      await Future.wait(workers);
      if (epoch == _readEpoch) {
        for (final MapEntry(key: name, value: entry) in groupEntries.entries) {
          final delay = groupDelay(name, {});
          if (delay == null) continue;
          final result = entry.withDelay(delay);
          for (final (nodes, index)
              in slots[name] ?? const <(List<ProxyEntry>, int)>[]) {
            nodes[index] = result;
          }
          _pendingLatency.remove(name)?.value = result;
          _groupProbes[name] = (
            selection: _selectionKey(name, groupMap),
            delay: delay,
          );
        }
      }
    } finally {
      if (epoch == _readEpoch) {
        _pendingLatency.clear();
        // Reorder a latency-sorted list only after the last worker finishes.
        notifyListeners();
      }
    }
  }

  void _retireReads() {
    _readEpoch++;
    _fetching = false;
    _pendingLatency.clear();
  }

  // Hiding the view stops polling and probes. A selection already submitted
  // can still take effect, so keep its confirmation ahead of the next poll.
  void pause() {
    final busy = testingLatency;
    _retireReads();
    if (busy) notifyListeners();
  }

  void _retireRequests() {
    _retireReads();
    _selectionEpoch++;
    if (_ownsOperations) _operations = SerialExecutor();
    _pendingSelections.clear();
  }

  void cancelPending() {
    final busy = testingLatency || _pendingSelections.isNotEmpty;
    _retireRequests();
    if (busy) notifyListeners();
  }

  void invalidate({bool keepSnapshot = false}) {
    _retireRequests();
    _groupProbes.clear();
    // A reconnect may display its last groups, but the new session has
    // to confirm its own members before any selection or delay request.
    _snapshotApi = null;
    outboundTypes = const {};
    if (!keepSnapshot) {
      _profile = null;
      groups = [];
      activeGroup = '';
      _leafNodeCount = 0;
      _lastPollRevision = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _retireRequests();
    super.dispose();
  }

  void invalidateIfProfileChanged() {
    final current = _activeProfile();
    if (_profile?.id != current?.id ||
        _profile?.runtimeContent != current?.runtimeContent) {
      invalidate();
    }
  }
}
