import 'dart:async';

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
  String? _activeProbeId;
  MihomoApi? _activeProbeApi;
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
    final pendingNames = {
      for (final node in group.nodes)
        if (isLatencyTestable(node)) node.name,
    };
    if (pendingNames.isEmpty) {
      _onToast('当前分组没有可测速的节点');
      return;
    }
    final groupMap = {for (final g in groups) g.name: g};
    final selectionKeys = {
      for (final g in groups) g.name: _selectionKey(g.name, groupMap),
    };
    final epoch = _readEpoch;
    _revision++;
    for (final name in pendingNames) {
      _pendingLatency[name] = null;
    }
    notifyListeners();
    try {
      var snapshot = await api.startProbe(group.name);
      if (epoch != _readEpoch || !identical(api, _apiProvider())) {
        unawaited(api.cancelProbe(snapshot.id));
        return;
      }
      _activeProbeId = snapshot.id;
      _activeProbeApi = api;
      for (final leaf in snapshot.leaves) {
        _pendingLatency.putIfAbsent(leaf.name, () => null);
      }
      for (final nested in snapshot.groups) {
        _pendingLatency.putIfAbsent(nested.name, () => null);
      }
      _applyProbeSnapshot(snapshot, selectionKeys);
      while (snapshot.running && epoch == _readEpoch) {
        snapshot = await api.getProbe(snapshot.id);
        if (epoch != _readEpoch) return;
        _applyProbeSnapshot(snapshot, selectionKeys);
        if (snapshot.running && epoch == _readEpoch) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
      }
    } catch (e) {
      if (epoch == _readEpoch) _onToast(errorText(e));
    } finally {
      if (identical(_activeProbeApi, api)) {
        _activeProbeId = null;
        _activeProbeApi = null;
      }
      if (epoch == _readEpoch) {
        _pendingLatency.clear();
        notifyListeners();
      }
    }
  }

  void _applyProbeSnapshot(
    ProbeJobSnapshot snapshot,
    Map<String, String> selectionKeys,
  ) {
    ProxyEntry? updateNode(String name, ProxyEntry Function(ProxyEntry) change) {
      ProxyEntry? updated;
      for (final group in groups) {
        for (var i = 0; i < group.nodes.length; i++) {
          final node = group.nodes[i];
          if (node.name != name) continue;
          final next = change(node);
          group.nodes[i] = next;
          updated ??= next;
        }
      }
      return updated;
    }

    for (final leaf in snapshot.leaves) {
      final outcome = leaf.outcome;
      if (outcome == 'pending') continue;
      if (outcome == 'busy' || outcome == 'aborted') {
        final current = updateNode(leaf.name, (node) => node);
        if (current != null) {
          _pendingLatency.remove(leaf.name)?.value = current;
        }
        continue;
      }
      final delay = outcome == 'ok' ? leaf.delay : 0;
      final updated = updateNode(leaf.name, (node) => node.withDelay(delay));
      if (updated != null) {
        _pendingLatency.remove(leaf.name)?.value = updated;
      }
    }
    for (final nested in snapshot.groups) {
      final delay = nested.delay;
      if (delay == null) continue;
      final updated = updateNode(
        nested.name,
        (node) => node.withDelay(delay),
      );
      if (updated != null) {
        final selection = selectionKeys[nested.name];
        if (selection != null) {
          _groupProbes[nested.name] = (selection: selection, delay: delay);
        }
        _pendingLatency.remove(nested.name)?.value = updated;
      }
    }
  }

  void _retireReads() {
    _readEpoch++;
    _fetching = false;
    final probeId = _activeProbeId;
    final probeApi = _activeProbeApi;
    _activeProbeId = null;
    _activeProbeApi = null;
    if (probeId != null && probeApi != null) {
      unawaited(probeApi.cancelProbe(probeId));
    }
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
