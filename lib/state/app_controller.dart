import 'dart:async';

import 'package:flutter/foundation.dart';

import '../client/runtime_snapshot.dart';
import '../models/models.dart';
import '../models/profile_catalog.dart';
import '../services/key_value_store.dart';
import '../services/mihomo_api.dart';
import '../services/mihomo_stream_client.dart';
import '../services/platform_adapter.dart';
import '../services/profile_file_picker.dart';
import '../domain/runtime_config.dart';
import '../utils/format.dart';
import 'core/core_launcher.dart';
import 'core/core_lifecycle.dart';
import 'core/core_session.dart';
import 'core/desktop_proxy.dart';
import 'core/profile_transaction.dart';
import 'features/settings_store.dart';
import 'features/per_app_proxy.dart';
import 'features/connection_feed.dart';
import 'features/exit_ip_monitor.dart';
import 'features/log_store.dart';
import 'features/profile_library.dart';
import 'features/profile_editor.dart';
import 'features/provider_refresh.dart';
import 'features/proxy_store.dart';
import 'features/traffic_store.dart';
import 'features/session_telemetry.dart';
import 'features/web_runtime.dart';

export 'features/profile_editor.dart' show ProfileEditSession;

part 'features/control_actions.dart';

class ToastData {
  ToastData(this.message, this.id);
  final String message;
  final int id;
}

class AppController extends ChangeNotifier {
  AppController({
    KeyValueStore? storage,
    CoreTarget? target,
    CoreLauncher launcher = const CoreLauncher(),
    SystemProxyWriter writeProxy = PlatformAdapter.setSystemProxy,
    MihomoStreamClient? streams,
    Future<String> Function(String)? fetchSubscription,
  }) : _storage = storage ?? KeyValueStore() {
    _settings = SettingsStore(_storage);
    _core = CoreLifecycle(
      target: target ?? CoreTarget.current,
      settings: _settings,
      profile: () => activeProfileOrNull,
      onChanged: _coreChanged,
      onWebProfiles: installWebProfiles,
      reloadProfiles: _reloadProfiles,
      onDiagnostic: logs.addSystem,
      onError: showToast,
      launcher: launcher,
      writeProxy: writeProxy,
    );
    _exitMonitor = ExitIpMonitor(
      apiProvider: () => _api,
      canProbe: () => _canProbeExit,
      probeDirect: () => !proxyMasterOn,
      onChanged: _publish,
      onToast: showToast,
    );
    _proxyStore = ProxyStore(
      operations: _core.operations,
      // Hiding a native window stops automatic polls. Explicit reads (e.g.
      // confirming an in-flight selection) still have a live local session.
      apiProvider: () =>
          _core.phase == CorePhase.running && !webReadOnly ? _visibleApi : null,
      modeProvider: () => routingMode,
      activeProfile: () => activeProfileOrNull,
      onChanged: _publish,
      onToast: showToast,
      onProxySelected: _onProxySelected,
      onCatalogConflict: isWeb ? () => _web.selectionConflict() : null,
    );
    connections = ConnectionFeed(
      apiProvider: () => _visibleApi,
      outboundTypes: () => _proxyStore.outboundTypes,
      onToast: showToast,
    );
    _profiles = ProfileLibrary(
      operations: _core.operations,
      storage: _storage,
      fetch: fetchSubscription,
      applyActiveProfile: applyActiveProfile,
      commitRemote: isWeb ? commitWebProfile : null,
      onRemoteApplied: _refreshWebProfile,
      onUnauthorized: _core.authenticationExpired,
      onChanged: () {
        if (_closed) return;
        // Remote installation notifies before WebRuntime starts its refresh.
        // Never publish a new active profile together with the old choices.
        if (isWeb) _proxyStore.invalidateIfProfileChanged();
        _publish();
      },
      onToast: showToast,
    );
    _providerRefresh = ProviderRefreshCoordinator(
      apiProvider: () => _visibleApi,
      coreRunning: () => _core.phase == CorePhase.running && !webReadOnly,
      profiles: () => profiles,
      activeProfileId: () => activeProfileId,
      onToast: showToast,
      onRefreshed: () => fetchProxies(silent: true),
    );
    if (isWeb) {
      _web = WebRuntime(
        core: _core,
        profiles: _profiles,
        applyLive: _applyWebState,
        onUnavailable: _invalidateWebRoute,
        onProfileChanged: () {
          _connectionsCleared();
          _proxyRouteChanged();
          return fetchProxies(silent: true);
        },
        onError: showToast,
        diagnostic: logs.addSystem,
      );
    }
    _telemetry = SessionTelemetry(
      streams: streams ?? MihomoStreamClient(),
      onTraffic: _traffic.accept,
      onLog: logs.accept,
      onNetwork: (_) => _handleNetworkChange(),
      pollConnections: () => unawaited(fetchConnections(silent: true)),
      pollMetadata: () {
        if (isWeb) unawaited(_web.sync());
        if (_needsProxyMetadata(activeTab)) {
          unawaited(fetchProxies(silent: true));
        }
      },
    );
  }

  final KeyValueStore _storage;
  late final SettingsStore _settings;
  late final CoreLifecycle _core;
  AppSettings get settings => _settings.value;
  set settings(AppSettings value) => _settings.value = value;
  late final ProfileLibrary _profiles;
  late final ProviderRefreshCoordinator _providerRefresh;

  List<Profile> get profiles => _profiles.profiles;
  set profiles(List<Profile> value) => _profiles.profiles = value;
  String get activeProfileId => _profiles.activeProfileId;
  set activeProfileId(String value) => _profiles.activeProfileId = value;
  Set<String> get updatingProfiles => _profiles.updatingProfiles;
  Profile? get activeProfileOrNull => _profiles.activeProfileOrNull;

  bool loaded = false;
  String? previewShell;
  bool get isWeb => _core.target == CoreTarget.web;
  bool get isAndroid => _core.target == CoreTarget.android;
  bool get isDesktopNative => _core.target == CoreTarget.desktop;

  // Navigation / UI state
  static const _webTabs = {
    'control',
    'proxies',
    'profiles',
    'connections',
    'logs',
  };
  String _activeTab = 'control';
  String get activeTab => _activeTab;
  set activeTab(String tab) {
    if (tab == _activeTab) return;
    if (_activeTab == 'perapp') {
      _retireSearchInput();
      perApp.discard();
    } else if (isAndroid || _searchExpanded) {
      clearSearch();
    }
    _activeTab = tab;
    if (isWeb && _webTabs.contains(tab)) PlatformAdapter.browserTab = tab;
  }

  // An Android window may narrow while its always-visible search has text.
  // The query stays in its feature store, even when the toolbar changes.
  bool _searchExpanded = false;
  int _searchEpoch = 0;
  ({String text, ValueChanged<String> update, Listenable listenable})?
  get _activeSearch => switch (activeTab) {
    'proxies' => (
      text: proxySearch,
      update: setProxySearch,
      listenable: proxyList,
    ),
    'connections' => (
      text: connections.search,
      update: connections.setSearch,
      listenable: connections,
    ),
    'logs' => (
      text: logs.search,
      update: logs.setSearch,
      listenable: logs.criteria,
    ),
    'perapp' => (
      text: perApp.search,
      update: perApp.setSearch,
      listenable: perApp,
    ),
    _ => null,
  };

  Listenable? get searchListenable => _activeSearch?.listenable;
  bool get hasSearchText => _activeSearch?.text.isNotEmpty == true;
  bool get mobileSearchOpen =>
      activeTab != 'perapp' && (_searchExpanded || isAndroid && hasSearchText);

  ValueChanged<String> searchInput(
    ValueChanged<String> update, {
    required bool mobile,
  }) {
    if (!mobile && !isAndroid) return update;
    final epoch = _searchEpoch;
    return (text) {
      if (_closed || epoch != _searchEpoch) return;
      _searchExpanded = mobile;
      update(text);
    };
  }

  void toggleMobileSearch() {
    if (mobileSearchOpen) {
      clearSearch();
    } else {
      if (_activeSearch == null || activeTab == 'perapp') {
        throw StateError('No search toggle on $activeTab');
      }
      _searchExpanded = true;
    }
    _publish();
  }

  void _retireSearchInput() {
    // Retire callbacks even if a wide field has not received any text yet.
    _searchEpoch++;
    _searchExpanded = false;
  }

  void clearSearch() {
    _retireSearchInput();
    _activeSearch?.update('');
  }

  late final _editor = ProfileEditor(
    library: _profiles,
    canUpdateSubscription: () =>
        switchingProfileId == null && !_checkingProfile,
    onChanged: _publish,
    onToast: showToast,
    onSubscriptionUpdated: (profile) => _providerRefresh.markUpdated(profile),
  );
  ProfileEditSession? get editorSession => _editor.session;
  bool get editorHasChanges => _editor.modified;
  bool get hasProtectedDraft => _editor.protected;
  Profile? get editingProfile => _editor.profile;
  String? get editingProfileId => editorSession?.id;

  final ValueNotifier<ToastData?> toastNotifier = ValueNotifier(null);
  int _toastSeq = 0;

  // Backend / core state
  MihomoApi? _api;
  MihomoApi? get _visibleApi => _core.webPaused ? null : _api;
  bool get webNeedsLogin => _core.needsLogin;
  bool get webReconnecting => _core.reconnecting;
  bool get hasRuntimeSnapshot => !webNeedsLogin && (running || webReconnecting);
  bool get webSnapshotUnavailable => isWeb && _web.snapshotUnavailable;
  bool get webReadOnly =>
      isWeb &&
      (!running || webNeedsLogin || !_visible || webSnapshotUnavailable);
  bool get running => _core.running;
  bool get connecting => _core.busy;
  String? get coreError => _core.error;
  CoreFailureKind? get coreFailureKind => _core.failureKind;

  bool get showStartupScreen =>
      !loaded || (!isWeb && !running && !_switchPending);

  bool get canCancelConfig =>
      canRetryStartup &&
      !isWeb &&
      loaded &&
      activeProfileOrNull != null &&
      coreFailureKind == CoreFailureKind.config &&
      !cleanupPending &&
      !reloadRequired;

  bool get canRetryStartup {
    if (_switchPending || connecting || _core.retryPending) return false;
    if (!loaded) return initializationError != null;
    if (isWeb) return !running && !webNeedsLogin && coreError != null;
    return !running && coreError != null;
  }

  String? get startupErrorDescription =>
      loaded ? coreError : initializationError;

  String? _webVersion;
  String get coreVersion => isWeb ? _webVersion ?? '' : _core.version;
  RuntimeSnapshot? _webSnapshot;
  ({bool? takeover, String mode})? _lastRoute;
  int get mixedPort => isWeb
      ? _webSnapshot?.mixedPort ?? defaultMixedPort
      : _core.mixedPort ?? defaultMixedPort;
  bool _unifiedDelay = false;
  bool get unifiedDelay => _unifiedDelay;
  String lanIp = '—';
  ExitIpInfo? get exitIpInfo => _exitMonitor.info;
  bool get checkingExitIp => _exitMonitor.checking;
  String? get exitIpError => _exitMonitor.error;

  final _traffic = TrafficStore();
  Listenable get traffic => _traffic;
  int get upSpeed => _traffic.up;
  int get downSpeed => _traffic.down;
  int get upTotal => hasRuntimeSnapshot ? _traffic.upTotal : 0;
  int get downTotal => hasRuntimeSnapshot ? _traffic.downTotal : 0;
  List<int> get downHistory => _traffic.downHistory;
  List<int> get upHistory => _traffic.upHistory;

  // Feature state
  late final ExitIpMonitor _exitMonitor;
  late final ProxyStore _proxyStore;
  late final ConnectionFeed connections;
  final logs = LogStore();
  late final SessionTelemetry _telemetry;
  late final WebRuntime _web;
  bool _visible = true;

  ProxyListState get proxyList => _proxyStore;
  List<ProxyGroup> get proxyGroups => _proxyStore.groups;
  set proxyGroups(List<ProxyGroup> value) => _proxyStore.groups = value;
  String get activeGroup => _proxyStore.activeGroup;
  set activeGroup(String value) => _proxyStore.activeGroup = value;
  String get proxySearch => _proxyStore.search;
  bool get proxySortLatency => _proxyStore.sortLatency;
  bool get testingLatency => _proxyStore.testingLatency;
  bool isLatencyPending(String name) => _proxyStore.isLatencyPending(name);

  late final perApp = PerAppProxy(
    settings: _settings,
    needsApply: () => _core.perAppRulesPending,
    apply: _core.refreshPerAppRules,
    onToast: showToast,
  );

  // Internal plumbing
  bool _disposed = false;
  bool get _closed => _disposed || _core.closed;
  int _infoRevision = 0;

  Profile get activeProfile => activeProfileOrNull!;

  bool get supportsTun => !isAndroid;
  bool get supportsSystemProxy => isDesktopNative;
  // Show the last authorized snapshot even while the transport is reconnecting.
  bool get supportsProfiles => !isWeb || hasRuntimeSnapshot;

  RuntimeRouting? get _observedRouting {
    if (!isWeb) return _core.localRouting;
    final live = _webSnapshot;
    return live == null ? null : (mode: live.mode, tunEnabled: live.tunEnabled);
  }

  RuntimeRouting get _routing => _observedRouting ?? settings.routing;
  String get routingMode => _routing.mode;
  bool get tunActive =>
      supportsTun && hasRuntimeSnapshot && _observedRouting?.tunEnabled == true;
  bool get systemProxyActive => _core.systemProxyActive;
  bool get systemProxyMayBeActive => _core.systemProxyMayBeActive;
  bool get proxyRestoreRequired => _core.proxyRestoreRequired;
  bool get cleanupPending => _core.cleanupPending;
  bool get proxyMasterOn =>
      isAndroid ? _core.vpnActive : systemProxyActive || tunActive;
  bool get reloadRequired => _core.reloadRequired;
  bool get routingReadOnly => webReadOnly || cleanupPending || reloadRequired;
  bool _switchPending = false;
  bool get masterBusy =>
      _switchPending || _core.busy || cleanupPending || reloadRequired;
  // A missing Web snapshot does not mean that TUN is off.
  bool get _canProbeExit =>
      running &&
      _visible &&
      !_closed &&
      !proxyRestoreRequired &&
      !routingReadOnly &&
      (!isWeb || _web.snapshotCurrent);

  int get leafNodeCount => _proxyStore.leafNodeCount;

  int? get coreProcessPid => _core.pid;

  ({int? nodes, bool loading}) profileNodeSummary(Profile profile) {
    final active = profile.id == activeProfileId;
    final live = active && hasRuntimeSnapshot && _proxyStore.loaded;
    if (profile.hasProxyProviders) {
      return live
          ? (nodes: _proxyStore.leafNodeCount, loading: false)
          : (nodes: null, loading: active && running);
    }
    final nodes = live && _proxyStore.leafNodeCount > profile.nodeCount
        ? _proxyStore.leafNodeCount
        : profile.nodeCount;
    return (nodes: nodes, loading: false);
  }

  /// The built-in GLOBAL group is only meaningful in global mode; there it
  /// leads the list so it is the default/first tab.
  List<ProxyGroup> get visibleProxyGroups => _proxyStore.visibleGroups;

  ProxyGroup? get currentGroup => _proxyStore.currentGroup;

  void _publish() {
    if (!_closed) notifyListeners();
  }

  void showToast(String message) {
    if (_closed) return;
    _toastSeq++;
    toastNotifier.value = ToastData(message, _toastSeq);
  }

  // ---------------------------------------------------------------------------
  // Initialization & persistence
  // ---------------------------------------------------------------------------

  String? initializationError;
  bool _initializing = false;

  Future<void> _reloadProfiles() async {
    try {
      await _storage.load().timeout(const Duration(seconds: 15));
      if (_closed) return;
      _profiles.load();
      _proxyStore.invalidate();
    } catch (_) {
      throw CoreException('无法重新读取配置库，请检查存储空间和访问权限后重试');
    }
  }

  Future<void> initialize() async {
    if (loaded || _initializing || _closed) return;
    _initializing = true;
    if (initializationError != null) {
      initializationError = null;
      _publish();
    }
    try {
      if (isDesktopNative) {
        await _core.recoverDesktopProxy();
        if (_closed) return;
      }
      await _storage.load().timeout(const Duration(seconds: 15));
      if (_closed) return;
      _settings.load();
      if (isWeb) {
        previewShell = _queryParam('shell');
        final tab = PlatformAdapter.browserTab;
        if (tab != null && _webTabs.contains(tab)) _activeTab = tab;
      } else {
        _profiles.load();
        final ips = await PlatformAdapter.lanIPv4s();
        if (_closed) return;
        if (ips.isNotEmpty) lanIp = ips.first;
      }
    } catch (error) {
      if (_closed) return;
      initializationError = error is CoreException
          ? error.message
          : '无法读取本地数据，请检查存储空间和访问权限后重试';
      _publish();
      return;
    } finally {
      _initializing = false;
    }
    loaded = true;
    _publish();
    if (isWeb) {
      await connectWeb();
    } else {
      unawaited(_core.start());
    }
  }

  String? _queryParam(String key) {
    final direct = Uri.base.queryParameters[key];
    if (direct != null) return direct;
    final fragment = Uri.base.fragment;
    final idx = fragment.indexOf('?');
    if (idx >= 0) {
      return Uri.splitQueryString(fragment.substring(idx + 1))[key];
    }
    return null;
  }

  Future<void> _persistSettings() async {
    try {
      await _settings.save();
    } catch (error) {
      showToast('保存设置失败：${errorText(error)}');
    }
  }

  Future<bool> prepareDesktopExit(Future<bool> Function() cleanup) =>
      _core.holdStartsDuringExit(cleanup);

  Future<void> get pendingSettings => _settings.pending;

  Future<void> saveWindowSize(double width, double height) async {
    if (!loaded) return;
    final w = width.round();
    final h = height.round();
    if (w < AppSettings.minWindowWidth || h < AppSettings.minWindowHeight) {
      return;
    }
    if (settings.windowWidth == w && settings.windowHeight == h) return;
    settings.windowWidth = w;
    settings.windowHeight = h;
    await _persistSettings();
  }

  Future<PickedProfileFile?> pickProfileFile() => ProfileFilePicker.pick();

  Future<void> startLocal() async {
    if (isDesktopNative) await _core.start();
  }

  Future<void> stopLocal() async {
    if (!isDesktopNative || _closed) return;
    _proxyStore.cancelPending();
    await _core.stop();
    if (_closed) return;
    if (!running) _proxyStore.invalidate();
    _publish();
  }

  Future<void> connectWeb() async {
    if (isWeb) await _core.start();
  }

  Future<void> reconnect() => _core.start();

  Future<void> cancelConfig() async {
    if (!canCancelConfig) return;
    try {
      await _profiles.clearActive();
    } catch (error) {
      logs.addSystem('取消当前配置失败：${errorText(error)}');
      return;
    }
    if (_closed || isWeb || running) return;
    await _core.start();
  }

  Future<void> retryStartup() async {
    if (!canRetryStartup) return;
    if (!loaded) {
      await initialize();
      return;
    }
    await _core.start();
  }

  void setForeground(bool foreground) {
    if (_closed || foreground == _visible) return;
    _visible = foreground;
    _core.setForeground(foreground);
    if (!foreground) {
      if (isWeb) _web.pauseSync();
      _telemetry.pause();
      _exitMonitor.invalidate(keepResult: isWeb);
      _infoRevision++;

      connections.pause();
      _proxyStore.pause();
    } else if (_api case final api?) {
      if (isWeb) {
        _publish();
        unawaited(_web.sync());
      }
      unawaited(_startTelemetry(api));
    }
  }

  void _coreChanged() {
    if (_closed) return;
    final api = webNeedsLogin ? null : _core.api;
    if (_api != null && !identical(_api, api)) _stopSession();
    if (webNeedsLogin) {
      _clearWebWorkspace();
    } else if (!isWeb && _core.phase == CorePhase.stopping && api == null) {
      _resetRuntimeState(keepProxies: isDesktopNative);
    }
    if (isWeb && api != null) _webVersion = _core.version;
    if (!isWeb && (!running || _core.phase == CorePhase.running)) {
      _syncRouting();
    }
    if (_core.phase == CorePhase.running && api != null && _api == null) {
      _api = api;
      if (isWeb) {
        logs.addSystem('已连接 Clash-X 服务（Mihomo $coreVersion）');
      } else {
        _unifiedDelay = runtimeUnifiedDelay(activeProfileOrNull);
        logs.addSystem(
          'Mihomo 内核已启动 (${coreVersion.isEmpty ? '未知版本' : coreVersion})',
        );
      }
      logs.addSystem('已加载配置：${activeProfileOrNull?.name ?? '无配置文件'}');
      unawaited(_startTelemetry(api));
      _providerRefresh.tryTrigger();
    }
    _publish();
  }

  void _clearWebWorkspace() {
    _editor.reset();
    _webVersion = null;
    _webSnapshot = null;
    lanIp = '—';
    _unifiedDelay = false;
    _retireSearchInput();
    _providerRefresh.clear();
    if (profiles.isNotEmpty) _profiles.disconnect(clear: true);
    _proxyStore.search = '';
    _resetRuntimeState();
    connections.reset();
    connections.setSearch('');
    logs.clear();
    logs.setSearch('');
    toastNotifier.value = null;
  }

  Future<void> _startTelemetry(MihomoApi api) async {
    if (!_visible || _closed || _telemetry.active) return;
    // Hiding, switching sessions or changing network invalidates this probe
    // even when the initial proxy list is still loading.
    final probeEpoch = _exitMonitor.epoch;
    _telemetry.start(api);
    await Future.wait([
      fetchConfigs(silent: true),
      fetchProxies(silent: true),
      fetchConnections(silent: true),
    ]);
    if (probeEpoch != _exitMonitor.epoch || _closed) return;
    _publish();
    unawaited(_exitMonitor.autoCheck());
  }

  void _resetRuntimeState({bool keepProxies = false}) {
    _traffic.reset();
    if (!keepProxies) _proxyStore.invalidate();
    _exitMonitor.invalidate();
  }

  Future<void> _runSwitch(Future<void> Function() action) async {
    // The core phase changes only once the command reaches the queue head.
    _switchPending = true;
    _publish();
    try {
      await action();
    } finally {
      _switchPending = false;
      _publish();
    }
  }

  Future<void> togglePower() async {
    if (canTogglePower) await _runSwitch(_core.toggleMaster);
  }

  Future<void> fetchConfigs({bool silent = false}) async {
    if (isWeb) return _web.refreshSnapshot(silent: silent);
    if (_api == null) return;
    final revision = ++_infoRevision;
    try {
      final configs = await _core.observeLocal();
      if (configs == null || revision != _infoRevision || _closed) return;
      _syncRouting();
      _unifiedDelay = configs.unifiedDelay;
      unawaited(_updateLan(configs, revision));
      _publish();
    } catch (error) {
      if (revision == _infoRevision && !_closed && !silent) {
        showToast(errorText(error));
      }
    }
  }

  Future<void> _updateLan(RuntimeSnapshot state, int revision) async {
    if (revision != _infoRevision || _closed) return;
    try {
      var address = state.lanIps.firstOrNull;
      if (address == null && !isWeb) {
        final ips = await PlatformAdapter.lanIPv4s();
        if (revision != _infoRevision || _closed) return;
        address = ips.firstOrNull;
      }
      if (lanIp != (address ?? '—')) {
        lanIp = address ?? '—';
        _publish();
      }
    } on Exception {
      // Keep the last address during transient platform failures.
    }
  }

  void _handleNetworkChange() {
    if (_closed || !running) return;
    logs.addSystem('检测到网络变化，已刷新内核网络与 DNS 缓存');
    unawaited(fetchConnections(silent: true));
    unawaited(fetchConfigs(silent: true));
    if (isWeb) {
      _invalidateWebRoute();
    } else {
      // Native sessions know their route even if the LAN read fails.
      _exitMonitor.invalidate();
      _scheduleExitCheck(300);
    }
  }

  // ---------------------------------------------------------------------------
  // Streams & timers
  // ---------------------------------------------------------------------------

  void _stopSession() {
    _infoRevision++;
    _api = null;
    _lastRoute = null;
    _telemetry.stop();
    if (isWeb) _web.disconnect();
    _exitMonitor.invalidate(keepResult: webReconnecting);
    if (!webReconnecting) _unifiedDelay = false;
    _proxyStore.invalidate(keepSnapshot: isDesktopNative || webReconnecting);
    connections.reset(keepSnapshot: webReconnecting);
  }

  Future<void> setMode(String mode) async {
    if (!canSetMode || !routingModes.containsKey(mode)) return;
    if (isWeb) return _web.change({'mode': mode});
    await _core.setMode(mode);
  }

  Future<void> setTun(bool value) async {
    if (!canSetTun) return;
    await _runSwitch(
      () => isWeb
          ? _web.change({
              'tun': {'enable': value},
            })
          : _core.setTun(value),
    );
  }

  Future<void> setSystemProxy(bool value) async {
    final restoring = !value && proxyRestoreRequired && !masterBusy;
    if (!canSetSystemProxy && !restoring) return;
    await _runSwitch(() => _core.setSystemProxy(value));
  }

  // The next confirmed route must trigger a probe, even if a write takes
  // precedence over the snapshot requested by a network change.
  void _invalidateWebRoute() {
    _lastRoute = (takeover: null, mode: routingMode);
    _exitMonitor.invalidate();
    _publish();
  }

  void _syncRouting() {
    final previous = _lastRoute;
    final modeChanged = previous?.mode != routingMode;
    if (modeChanged) {
      _proxyStore.syncActiveGroupForMode();
      if (previous != null) _connectionsCleared();
    }
    // Offline mode preferences also control the cached group list.
    if (!running) return;
    final takeover = proxyRestoreRequired ? null : proxyMasterOn;
    _lastRoute = (takeover: takeover, mode: routingMode);
    // A new session already gets its initial probe from _startTelemetry.
    if (previous == null) return;
    if (previous.takeover != takeover) {
      _exitMonitor.invalidate();
      _scheduleExitCheck(300);
    } else if (modeChanged) {
      _proxyRouteChanged();
    }
  }

  void _proxyRouteChanged() {
    if (proxyMasterOn) _scheduleExitCheck();
  }

  void _onProxySelected() {
    _proxyRouteChanged();
    connections.pause();
    _refreshConnections();
  }

  void _refreshConnections() {
    if (running && _visible && _api != null) {
      unawaited(fetchConnections(silent: true));
    }
  }

  void _connectionsCleared() {
    if (_closed) return;
    connections.reset();
    _refreshConnections();
  }

  void _scheduleExitCheck([int delayMs = 450]) {
    if (_canProbeExit) _exitMonitor.schedule(delayMs);
  }

  Future<void> checkExitIp({bool silent = false}) async {
    if (proxyRestoreRequired) {
      if (!silent) showToast('请先还原系统代理，再检查出口');
      return;
    }
    if (!silent && !canCheckExit) return;
    await _exitMonitor.check(silent: silent);
  }

  // ---------------------------------------------------------------------------
  // Proxies
  // ---------------------------------------------------------------------------

  Future<void> fetchProxies({bool silent = false}) =>
      _proxyStore.fetch(silent: silent);

  void selectGroup(String name) => _proxyStore.selectGroup(name);

  void setProxySearch(String value) => _proxyStore.setSearch(value);

  void toggleProxySort() => _proxyStore.toggleSort();

  Future<void> selectNode(String nodeName) {
    // Bind the click to the catalog the user saw, even if another selection
    // is still queued when a different browser changes the active profile.
    final revision = _profiles.revision;
    if (isWeb && revision == null) return Future.value();
    return _proxyStore.selectNode(nodeName, revision: revision);
  }

  Future<void> testLatency() => _proxyStore.testLatency();

  // ---------------------------------------------------------------------------
  // Connections
  // ---------------------------------------------------------------------------

  Future<void> fetchConnections({bool silent = false}) =>
      connections.fetch(silent: silent);

  Future<void> closeConnection(ConnectionItem item) => connections.close(item);

  Future<void> clearConnections() => connections.clear();

  // ---------------------------------------------------------------------------
  // Profiles
  // ---------------------------------------------------------------------------

  @protected
  void installWebProfiles(ProfileCatalog catalog) {
    _profiles.connect(catalog);
    _proxyStore.invalidateIfProfileChanged();
    _providerRefresh.tryTrigger();
  }

  void _applyWebState(RuntimeSnapshot live) {
    _webSnapshot = live;
    _infoRevision++;
    _unifiedDelay = live.unifiedDelay;
    _syncRouting();
    unawaited(_updateLan(live, _infoRevision));
    _publish();
  }

  void _refreshWebProfile() {
    if (_api == null || _closed) return;
    _connectionsCleared();
    // Explicit reapplication must also refresh an unchanged profile.
    _proxyStore.invalidate();
    unawaited(fetchProxies(silent: true));
    unawaited(_web.refreshSnapshot(silent: true));
    _providerRefresh.tryTrigger();
    if (proxyMasterOn) _invalidateWebRoute();
  }

  @protected
  Future<String> commitWebProfile(ProfileChange change, Profile? active) {
    if (change.apply) _proxyStore.cancelPending();
    return _web.commit(change, () => _runtimeYaml(active, active: true));
  }

  String? _switchingProfileId;
  bool _checkingProfile = false;
  int _profileSelectToken = 0;
  String? get switchingProfileId => _switchingProfileId;

  void _refreshProvidersIfActive(String id) {
    if (activeProfileId == id) _providerRefresh.tryTrigger();
  }

  Future<void> selectProfile(String id) async {
    if (!canSelectProfile) return;
    if (!_profiles.selectsOnTap(id)) {
      _refreshProvidersIfActive(id);
      return;
    }
    final token = ++_profileSelectToken;
    if (isWeb && activeProfileId == id) {
      final profile = activeProfileOrNull;
      if (profile != null) {
        String? yaml;
        try {
          yaml = _runtimeYaml(profile, active: true);
        } catch (_) {
          yaml = null;
        }
        if (yaml != null) {
          _checkingProfile = true;
          _publish();
          try {
            final same = await _web.runtimeMatches(profileId: id, yaml: yaml);
            _checkingProfile = false;
            if (token != _profileSelectToken ||
                webNeedsLogin ||
                !canSelectProfile) {
              _publish();
              return;
            }
            if (same) {
              _publish();
              _refreshProvidersIfActive(id);
              return;
            }
          } catch (_) {
            if (_checkingProfile) {
              _checkingProfile = false;
              _publish();
            }
            rethrow;
          }
        }
      }
    }
    _switchingProfileId = id;
    _publish();
    try {
      await _profiles.select(id);
      _refreshProvidersIfActive(id);
    } finally {
      _switchingProfileId = null;
      _publish();
    }
  }

  String _runtimeYaml(Profile? profile, {bool active = false}) {
    // Android pins the listener in Go. Its recovery file must contain the
    // requested port rather than the temporary one shown in the preview.
    final useLivePort =
        isWeb ||
        running &&
            (active
                ? isDesktopNative
                : profile != null && profile.id == activeProfileId);
    return buildRuntimeConfig(
      profile: profile,
      routing: _routing,
      mixedPort: useLivePort ? mixedPort : null,
      isAndroid: isAndroid,
    );
  }

  Future<void> applyActiveProfile(Profile? active, ProfileCommit commit) async {
    _proxyStore.cancelPending();
    await _core.applyQueuedProfile(
      active,
      ProfileTransaction(
        candidate: () => _runtimeYaml(active, active: true),
        previous: () => _runtimeYaml(activeProfileOrNull, active: true),
        commit: ([publish]) async {
          await commit(publish);
          if (!_closed) _proxyStore.invalidate();
        },
      ),
    );
    _connectionsCleared();
    _unifiedDelay = runtimeUnifiedDelay(activeProfileOrNull);
    if (_closed || !running || !_visible) return;
    // Refresh the two read models outside the write queue. Both discard
    // replies superseded by a later operation.
    unawaited(fetchConfigs(silent: true));
    unawaited(fetchProxies(silent: true));
    _proxyRouteChanged();
    _providerRefresh.tryTrigger();
  }

  Future<void> saveProfile({
    required String profileId,
    String? name,
    String? url,
    String? rawYaml,
    String? expectedRawYaml,
    Profile? expectedMetadata,
  }) => _profiles.save(
    profileId: profileId,
    name: name,
    url: url,
    rawYaml: rawYaml,
    expectedRawYaml: expectedRawYaml,
    expectedMetadata: expectedMetadata,
  );

  Future<void> addUrlProfile({required String name, required String url}) =>
      _profiles.addUrl(name: name, url: url);

  Future<void> saveSubscription(
    Profile source, {
    String? name,
    String? url,
  }) async {
    if (switchingProfileId != null || _checkingProfile) {
      throw CoreException('正在切换配置，请稍后再更新');
    }
    final before = _profiles.find(source.id);
    await _profiles.saveSubscription(source, name: name, url: url);
    final current = _profiles.find(source.id);
    if (current != null && _subscriptionChanged(before, current)) {
      _providerRefresh.markUpdated(current);
    }
  }

  static bool _subscriptionChanged(Profile? before, Profile after) =>
      before == null ||
      before.updatedAt != after.updatedAt ||
      before.rawYaml != after.rawYaml;

  Future<void> addLocalProfile({
    required String name,
    required String content,
  }) => _profiles.addLocal(name: name, content: content);

  Future<bool> updateProfile(String id) async {
    final profile = _profiles.find(id);
    if (profile == null || !canUpdateProfile(profile)) return false;
    final updated = await _profiles.update(id);
    final current = _profiles.find(id);
    if (updated && current != null && _subscriptionChanged(profile, current)) {
      _providerRefresh.markUpdated(current);
    }
    return updated;
  }

  Future<void> updateAllProfiles() async {
    if (!canUpdateAllProfiles) return;
    final before = {for (final profile in profiles) profile.id: profile};
    await _profiles.updateAll();
    for (final profile in profiles) {
      if (profile.isSubscription &&
          _subscriptionChanged(before[profile.id], profile)) {
        _providerRefresh.markUpdated(profile, trigger: false);
      }
    }
    _providerRefresh.tryTrigger();
  }

  Future<void> deleteProfile(String id) async {
    final session = editorSession;
    if (session?.id == id && hasProtectedDraft) {
      showToast('请先保存或放弃正在编辑的配置');
      return;
    }
    _providerRefresh.invalidate(id);
    await _profiles.delete(id);
    if (session?.id == id &&
        identical(editorSession, session) &&
        _profiles.find(id) == null) {
      closeEditor();
    }
  }

  void openEditor(String profileId) {
    final profile = _profiles.find(profileId);
    if (profile == null) return;
    _showEditor(ProfileEditSession.edit(profile));
  }

  void previewProfile(String profileId) {
    if (!supportsProfiles) return;
    final profile = _profiles.find(profileId);
    if (profile == null) return;
    final String yaml;
    try {
      yaml = _runtimeYaml(profile);
    } catch (error) {
      showToast('预览失败：${errorText(error)}');
      return;
    }
    _showEditor(ProfileEditSession.preview(profile, yaml));
  }

  void _showEditor(ProfileEditSession session) {
    if (!supportsProfiles || !_editor.open(session)) return;
    activeTab = 'profiles';
    _publish();
  }

  void closeEditor({bool discard = false}) => _editor.close(discard: discard);
  Future<void> saveEditor(ProfileEditSession session) => _editor.save(session);

  // ---------------------------------------------------------------------------
  // UI helpers
  // ---------------------------------------------------------------------------

  bool _needsProxyMetadata(String tab) =>
      tab == 'proxies' || tab == 'control' || tab == 'connections';

  void setTab(String tab) {
    if (activeTab == tab || hasProtectedDraft) return;
    activeTab = tab;
    if (isWeb && tab == 'profiles') unawaited(_web.sync());
    if (tab != 'profiles') _editor.reset();
    _publish();
    if (_needsProxyMetadata(tab)) {
      unawaited(fetchProxies(silent: true));
    }
    if (tab == 'connections') unawaited(fetchConnections(silent: true));
    if (isAndroid && tab == 'perapp') unawaited(perApp.load());
  }

  void toggleTheme() {
    settings.darkMode = !settings.darkMode;
    _persistSettings();
    _publish();
  }

  Future<void> shutdown({bool fast = false}) async {
    if (isDesktopNative) _profiles.pauseWrites();
    try {
      await _core.shutdown(fast: fast);
    } catch (_) {
      if (isDesktopNative) _profiles.resumeWrites();
      rethrow;
    }
    if (!_disposed) _stopSession();
  }

  @override
  void dispose() {
    _disposed = true;
    _providerRefresh.close();
    perApp.dispose();
    _stopSession();
    _core.dispose();
    _proxyStore.dispose();
    _exitMonitor.dispose();
    _traffic.dispose();
    connections.dispose();
    logs.dispose();
    toastNotifier.dispose();
    super.dispose();
  }
}
