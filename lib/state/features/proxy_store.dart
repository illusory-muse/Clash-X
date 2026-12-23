import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';
import '../../domain/proxy_parser.dart';
import '../../utils/format.dart';
import '../../utils/serial_executor.dart';

class ProxyStore {
  ProxyStore({
    required MihomoApi? Function() apiProvider,
    required String Function() modeProvider,
    required Profile? Function() activeProfile,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    VoidCallback? onProxySelected,
    Future<void> Function()? onCatalogConflict,
  }) : _apiProvider = apiProvider,
       _modeProvider = modeProvider,
       _activeProfile = activeProfile,
       _onChanged = onChanged,
       _onToast = onToast,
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
  Map<String, ProxyEntry> _pendingLatency = {};
  int _epoch = 0;
  int _revision = 0;
  bool _fetching = false;

  SerialExecutor _selections = SerialExecutor();
  bool _selecting = false;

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

  Future<void> fetch({bool silent = false}) async {
    final api = _apiProvider();
    if (api == null || _fetching || _selecting || testingLatency) return;
    _profile = _activeProfile();
    final epoch = _epoch;
    final revision = _revision;
    _fetching = true;
    try {
      final results = await Future.wait([
        api.getProxies(),
        api.getProviderProxies(),
      ]);
      if (epoch != _epoch || revision != _revision) return;
      final parsed = parseProxies(
        results[0],
        results[1],
        _profile?.groupOrder ?? const [],
      );
      final count = parsed.leafNodeCount;
      final changed =
          _lastPollRevision != revision ||
          count != _leafNodeCount ||
          !_sameGroups(parsed.groups);
      _lastPollRevision = revision;
      _snapshotApi = api;
      _leafNodeCount = count;
      outboundTypes = parsed.outboundTypes;
      groups = parsed.groups;
      activeGroup = currentGroup?.name ?? '';
      if (changed) _onChanged();
    } catch (e) {
      if (epoch == _epoch && !silent) _onToast(errorText(e));
    } finally {
      if (epoch == _epoch) _fetching = false;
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

  Future<void> selectNode(String nodeName, {String? revision}) async {
    final api = _apiProvider();
    final group = currentGroup;
    if (api == null) {
      _onToast('内核未运行');
      return;
    }
    if (!identical(api, _snapshotApi) ||
        group == null ||
        !group.nodes.any((node) => node.name == nodeName)) {
      _onToast('节点列表已变化，请刷新后重试');
      return;
    }
    if (!group.canSelect) {
      _onToast('「${group.name}」是${group.displayType}分组，无法手动切换');
      return;
    }
    final epoch = _epoch;
    await _selections.run(() async {
      if (epoch != _epoch || !identical(api, _apiProvider())) return;
      final index = groups.indexWhere((g) => g.name == group.name);
      if (index < 0 ||
          !groups[index].canSelect ||
          !groups[index].nodes.any((node) => node.name == nodeName)) {
        return;
      }
      final previous = groups[index].now;
      if (previous == nodeName) return;
      _revision++;
      _selecting = true;
      _setSelection(index, nodeName);
      try {
        await api.selectProxy(group.name, nodeName, revision: revision);
        if (epoch == _epoch) _onProxySelected?.call();
      } catch (e) {
        if (epoch != _epoch) return;
        final conflict =
            revision != null && e is ApiException && e.statusCode == 409;
        if (conflict) invalidate(keepSnapshot: true);
        final refreshEpoch = _epoch;
        _setSelection(index, previous);
        _onToast(errorText(e));
        if (conflict) {
          await _onCatalogConflict?.call();
          // A changed profile already started a refresh in its own epoch.
          if (refreshEpoch == _epoch) await fetch(silent: true);
        }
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
    if (testingLatency) return;
    if (group == null || !identical(api, _snapshotApi)) {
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
    _pendingLatency = byName;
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
        byName.remove(node.name);
        _onChanged();
      }
    }

    try {
      final workers = List.generate(min(6, targets.length), (_) => worker());
      await Future.wait(workers);
    } finally {
      if (epoch == _epoch && byName.isNotEmpty) {
        byName.clear();
        _onChanged();
      }
    }
  }

  void pause() {
    _epoch++;
    _selections = SerialExecutor();
    _selecting = false;
    _fetching = false;
    _pendingLatency.clear();
  }

  void invalidate({bool keepSnapshot = false}) {
    pause();
    // A reconnect may display its last groups, but the new session has
    // to confirm its own members before any selection or delay request.
    _snapshotApi = null;
    outboundTypes = const {};
    if (keepSnapshot) return;
    _profile = null;
    groups = [];
    activeGroup = '';
    _leafNodeCount = 0;
    _lastPollRevision = null;
  }

  void invalidateIfProfileChanged() {
    final current = _activeProfile();
    if (_profile?.id != current?.id ||
        _profile?.rawYaml != current?.rawYaml ||
        _profile?.isSubscription != current?.isSubscription) {
      invalidate();
    }
  }
}
