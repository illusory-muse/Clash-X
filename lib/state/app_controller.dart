import 'dart:async';

import 'package:flutter/foundation.dart';

import '../client/runtime_snapshot.dart';
import '../models/models.dart';
import '../models/profile_catalog.dart';
import '../services/android_vpn.dart';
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
import 'features/connection_feed.dart';
import 'features/exit_ip_monitor.dart';
import 'features/log_store.dart';
import 'features/profile_library.dart';
import 'features/proxy_store.dart';
import 'features/traffic_store.dart';
import 'features/session_telemetry.dart';
import 'features/web_runtime.dart';

typedef RecoveryNotice = ({
  String title,
  String message,
  String action,
  Future<void> Function() retry,
});

class ToastData {
  ToastData(this.message, this.id);
  final String message;
  final int id;
}

class ProfileEditSession {
  ProfileEditSession.edit(this.profile, String? draft)
    : original = profile.rawYaml,
      initialText = draft ?? profile.rawYaml;

  ProfileEditSession.preview(this.profile, this.initialText) : original = null;

  final Profile profile;
  String get id => profile.id;
  String? original;
  final String initialText;
  late String text = initialText;
  bool saving = false;
  bool get readOnly => original == null;
  bool get modified => !readOnly && text != original;

  void textChanged(String value) => text = value;
}

class AppController extends ChangeNotifier {
  AppController({
    KeyValueStore? storage,
    CoreTarget? target,
    CoreLauncher launcher = const CoreLauncher(),
    SystemProxyWriter writeProxy = PlatformAdapter.setSystemProxy,
    MihomoStreamClient? streams,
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
      canProbe: () => canCheckExit && !_closed && _visible,
      probeDirect: () => _exitProbeDirect,
      onChanged: _publish,
      onToast: showToast,
    );
    _proxyStore = ProxyStore(
      apiProvider: () =>
          _core.phase == CorePhase.running && !webReadOnly ? _visibleApi : null,
      modeProvider: () => routingMode,
      activeProfile: () => activeProfileOrNull,
      onChanged: _publish,
      onToast: showToast,
      onProxySelected: () => _scheduleExitCheck(500),
      onCatalogConflict: isWeb ? () => _web.selectionConflict() : null,
    );
    connections = ConnectionFeed(
      apiProvider: () => _visibleApi,
      outboundTypes: () => _proxyStore.outboundTypes,
      onToast: showToast,
    );
    _profiles = ProfileLibrary(
      storage: _storage,
      applyActiveProfile: applyActiveProfile,
      commitRemote: isWeb ? commitWebProfile : null,
      onRemoteApplied: () {
        if (_api == null || _closed) return;
        _web.profileApplied();
        unawaited(_refreshWebState(true));
      },
      onUnauthorized: _core.authenticationExpired,
      onChanged: () {
        // Remote installation notifies before WebRuntime starts its refresh.
        // Never publish a new active profile together with the old choices.
        if (isWeb) _proxyStore.invalidateIfProfileChanged();
        _publish();
      },
      onToast: showToast,
    );
    if (isWeb) {
      _web = WebRuntime(
        core: _core,
        profiles: _profiles,
        applyLive: _applyWebState,
        onUnavailable: _publish,
        onCatalogChanged: _refreshWebState,
        onError: showToast,
        diagnostic: logs.addSystem,
      );
    }
    _telemetry = SessionTelemetry(
      streams: streams ?? MihomoStreamClient(),
      onTraffic: _traffic.accept,
      onLog: logs.accept,
      onNetwork: _onNetworkEvent,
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
    _activeTab = tab;
    if (isWeb && _webTabs.contains(tab)) PlatformAdapter.browserTab = tab;
  }

  ValueChanged<String>? _mobileSearch;
  bool get mobileSearchOpen => _mobileSearch != null;

  ValueChanged<String> searchInput(
    ValueChanged<String> desktop, {
    required bool mobile,
  }) {
    if (!mobile) return desktop;
    final session = _mobileSearch;
    return (text) {
      if (identical(session, _mobileSearch)) session?.call(text);
    };
  }

  void toggleMobileSearch() {
    if (mobileSearchOpen) {
      _closeMobileSearch();
    } else {
      final update = switch (activeTab) {
        'proxies' => setProxySearch,
        'connections' => connections.setSearch,
        'logs' => logs.setSearch,
        _ => throw StateError('No search on $activeTab'),
      };
      _mobileSearch = (text) => update(text);
    }
    _publish();
  }

  void _closeMobileSearch() {
    final update = _mobileSearch;
    _mobileSearch = null;
    update?.call('');
  }

  ProfileEditSession? _editor;
  ProfileEditSession? get editorSession => _editor;
  bool get editorHasChanges => _editor?.modified ?? false;
  bool get hasProtectedDraft => editorHasChanges || _editor?.saving == true;
  Profile? get editingProfile {
    final session = _editor;
    if (session == null) return null;
    return _profiles.find(session.id) ?? session.profile;
  }

  String? get editingProfileId => _editor?.id;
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
  String? _webVersion;
  String get coreVersion => isWeb ? _webVersion ?? '' : _core.version;
  RuntimeSnapshot? _webSnapshot;
  int get mixedPort => isWeb
      ? _webSnapshot?.mixedPort ?? defaultMixedPort
      : _core.mixedPort ??
            runtimeMixedPort(activeProfileOrNull) ??
            defaultMixedPort;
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
  int get upTotal => _traffic.upTotal;
  int get downTotal => _traffic.downTotal;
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

  List<ProxyGroup> get proxyGroups => _proxyStore.groups;
  set proxyGroups(List<ProxyGroup> value) => _proxyStore.groups = value;
  String get activeGroup => _proxyStore.activeGroup;
  set activeGroup(String value) => _proxyStore.activeGroup = value;
  String get proxySearch => _proxyStore.search;
  bool get proxySortLatency => _proxyStore.sortLatency;
  bool get testingLatency => _proxyStore.testingLatency;
  bool isLatencyPending(String name) => _proxyStore.isLatencyPending(name);

  // Per-app proxy
  List<InstalledApp> installedApps = [];
  bool appsLoading = false;
  bool appsLoaded = false;

  // Internal plumbing
  Timer? _perAppApplyTimer;
  bool _disposed = false;
  bool get _closed => _disposed || _core.closed;
  int _sessionId = 0;
  int _infoRevision = 0;
  int? _networkRevision;

  Profile get activeProfile => activeProfileOrNull!;

  bool get supportsTun => isDesktopNative || isWeb;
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
  bool get masterBusy => _core.busy || cleanupPending || reloadRequired;
  bool get canCheckExit => running && !proxyRestoreRequired && !cleanupPending;
  bool get vpnUnconfirmed => isAndroid && !running && coreError != null;

  String get powerAction {
    if (isAndroid) {
      if (vpnUnconfirmed) return '重新连接并开启 VPN';
      return proxyMasterOn ? '断开 VPN' : '连接 VPN';
    }
    if (!_core.desktopMasterRequested) return '开启代理';
    return running ? '关闭代理' : '取消代理恢复';
  }

  RecoveryNotice? get recoveryNotice {
    if (connecting) return null;
    if (proxyRestoreRequired) {
      return (
        title: '系统代理待还原',
        message: '部分应用可能无法联网。请重试还原，若仍失败，请检查系统网络设置中的本地代理地址。',
        action: '还原代理',
        retry: running ? () => setSystemProxy(false) : stopLocal,
      );
    }
    final message = coreError;
    if (running || message == null) return null;
    return (
      title: cleanupPending
          ? '内核退出待确认'
          : reloadRequired
          ? '配置库待核对'
          : vpnUnconfirmed
          ? 'VPN 状态待确认'
          : '内核未运行',
      message: message,
      action: reloadRequired ? '重新加载' : '重试',
      retry: reconnect,
    );
  }

  /// When the master proxy switch is off the system's real egress is direct,
  /// so exit detection should bypass the core's mixed proxy port.
  bool get _exitProbeDirect => !isWeb && !proxyMasterOn;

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
    if (!isDesktopNative) return;
    await _core.stop();
    if (!running) _proxyStore.invalidate();
    _publish();
  }

  Future<void> connectWeb() async {
    if (isWeb) await _core.start();
  }

  Future<void> reconnect() => _core.start();

  void setForeground(bool foreground) {
    if (_closed || foreground == _visible) return;
    _visible = foreground;
    _core.setForeground(foreground);
    if (!foreground) {
      if (isWeb) {
        _web.pauseSync();
        _sessionId++;
      }
      _telemetry.stop();
      _exitMonitor.invalidate(keepResult: isWeb);
      _infoRevision++;

      connections.pause();
      _proxyStore.pause();
    } else if (_api case final api?) {
      _telemetry.start(api);
      if (isWeb) {
        _publish();
        unawaited(_web.sync());
      }
      unawaited(_refreshSession());
    }
  }

  void _coreChanged() {
    if (_closed) return;
    if (proxyRestoreRequired) _exitMonitor.invalidate();
    final api = webNeedsLogin ? null : _core.api;
    if (_api != null && !identical(_api, api)) _stopSession();
    if (webNeedsLogin) {
      _clearWebWorkspace();
    } else if (!isWeb && _core.phase == CorePhase.stopping && api == null) {
      _resetRuntimeState(keepProxies: isDesktopNative);
    }
    if (isWeb && api != null) _webVersion = _core.version;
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
      if (_visible) {
        _telemetry.start(api);
        unawaited(_refreshSession());
      }
    }
    _publish();
  }

  void _clearWebWorkspace() {
    _editor = null;
    _webVersion = null;
    _webSnapshot = null;
    lanIp = '—';
    _unifiedDelay = false;
    _closeMobileSearch();
    if (profiles.isNotEmpty) _profiles.disconnect(clear: true);
    _resetRuntimeState();
    _proxyStore.activeGroup = '';
    _proxyStore.search = '';
    connections.reset();
    connections.setSearch('');
    logs.clear();
    logs.setSearch('');
    toastNotifier.value = null;
  }

  Future<void> _refreshSession() async {
    final session = _sessionId;
    await Future.wait([
      fetchConfigs(silent: true),
      fetchProxies(silent: true),
      fetchConnections(silent: true),
    ]);
    if (session != _sessionId || _closed || !_visible) return;
    _publish();
    unawaited(_exitMonitor.autoCheck());
  }

  void _resetRuntimeState({bool keepProxies = false}) {
    _traffic.reset();
    if (!keepProxies) _proxyStore.invalidate();
    _exitMonitor.invalidate();
  }

  Future<void> togglePower() async {
    if (isWeb || masterBusy) return;
    await _core.toggleMaster();
    _scheduleExitCheck();
  }

  Future<void> fetchConfigs({bool silent = false}) async {
    if (isWeb) return _web.refreshSnapshot(silent: silent);
    if (_api == null) return;
    final revision = ++_infoRevision;
    final previous = routingMode;
    try {
      final configs = await _core.observeLocal();
      if (configs == null || revision != _infoRevision || _closed) return;
      if (previous != routingMode) _proxyStore.syncActiveGroupForMode();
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

  void _onNetworkEvent(Map<String, dynamic> event) {
    final revision = event['revision'];
    if (revision is! int) return;
    final previous = _networkRevision;
    _networkRevision = revision;
    final reason = event['reason'];
    if (reason is String && reason.isNotEmpty) {
      _handleNetworkChange();
    } else if (previous != null && revision != previous) {
      _handleNetworkChange();
    }
  }

  void _handleNetworkChange() {
    if (_closed || !running) return;
    logs.addSystem('检测到网络变化，已刷新内核网络与 DNS 缓存');
    _exitMonitor.invalidate();
    unawaited(fetchConfigs(silent: true));
    unawaited(fetchConnections(silent: true));
    _scheduleExitCheck(300);
  }

  // ---------------------------------------------------------------------------
  // Streams & timers
  // ---------------------------------------------------------------------------

  void _stopSession() {
    _sessionId++;
    _infoRevision++;
    _api = null;
    _networkRevision = null;
    _telemetry.stop();
    if (isWeb) _web.disconnect();
    _exitMonitor.invalidate(keepResult: webReconnecting);
    if (!webReconnecting) _unifiedDelay = false;
    _proxyStore.invalidate(keepSnapshot: isDesktopNative || webReconnecting);
    connections.reset(keepSnapshot: webReconnecting);
  }

  Future<void> setMode(String mode) async {
    if (!routingModes.containsKey(mode)) return;
    if (isWeb) {
      await _web.change({'mode': mode});
    } else {
      await _core.setMode(mode);
    }
    if (_closed || routingMode != mode) return;
    _proxyStore.syncActiveGroupForMode();
    _scheduleExitCheck(500);
    _publish();
  }

  Future<void> setTun(bool value) async {
    if (isAndroid || masterBusy) return;
    if (isWeb) {
      await _web.change({
        'tun': {'enable': value},
      });
    } else {
      await _core.setTun(value);
    }
    _scheduleExitCheck();
  }

  Future<void> setSystemProxy(bool value) async {
    if (masterBusy) return;
    await _core.setSystemProxy(value);
    _scheduleExitCheck();
  }

  void _scheduleExitCheck([int delayMs = 450]) {
    if (!_closed && running && _visible) _exitMonitor.schedule(delayMs);
  }

  Future<void> checkExitIp({bool silent = false}) async {
    if (proxyRestoreRequired) {
      if (!silent) showToast('请先还原系统代理，再检查出口');
      return;
    }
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
  }

  void _applyWebState(RuntimeSnapshot live) {
    final previous = routingMode;
    _webSnapshot = live;
    _infoRevision++;
    _unifiedDelay = live.unifiedDelay;
    if (previous != routingMode) _proxyStore.syncActiveGroupForMode();
    unawaited(_updateLan(live, _infoRevision));
    _publish();
  }

  Future<void> _refreshWebState(bool changed) async {
    if (!changed) return;
    _proxyStore.invalidate();
    if (_visible) await fetchProxies(silent: true);
    _scheduleExitCheck(400);
  }

  @protected
  Future<String> commitWebProfile(ProfileChange change, Profile? active) {
    if (change.apply) _proxyStore.pause();
    return _web.commit(change, () => _runtimeYaml(active, active: true));
  }

  Future<void> selectProfile(String id) => _profiles.select(id);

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
    _proxyStore.pause();
    await _core.applyProfile(
      active,
      ProfileTransaction(
        candidate: () => _runtimeYaml(active, active: true),
        previous: () => _runtimeYaml(activeProfileOrNull, active: true),
        commit: ([publish]) async {
          await commit(publish);
          _proxyStore.invalidate();
        },
      ),
    );
    _unifiedDelay = runtimeUnifiedDelay(activeProfileOrNull);
    if (_closed || !running || !_visible) return;
    await Future.wait([fetchConfigs(silent: true), fetchProxies(silent: true)]);
    _scheduleExitCheck(400);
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

  Future<void> addLocalProfile({
    required String name,
    required String content,
  }) => _profiles.addLocal(name: name, content: content);

  Future<bool> updateProfile(String id) => _profiles.update(id);

  Future<void> updateAllProfiles() => _profiles.updateAll();

  Future<void> deleteProfile(String id) async {
    final session = _editor;
    if (session?.id == id && hasProtectedDraft) {
      showToast('请先保存或放弃正在编辑的配置');
      return;
    }
    await _profiles.delete(id);
    if (session?.id == id &&
        identical(_editor, session) &&
        _profiles.find(id) == null) {
      closeEditor();
    }
  }

  void openEditor(String profileId, {String? rawDraft}) {
    final profile = _profiles.find(profileId);
    if (profile == null) return;
    _showEditor(ProfileEditSession.edit(profile, rawDraft));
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
    if (!supportsProfiles) return;
    if (hasProtectedDraft) {
      showToast('编辑器有未保存的修改，请先保存或返回');
      return;
    }
    _editor = session;
    _closeMobileSearch();
    activeTab = 'profiles';
    _publish();
  }

  void closeEditor({bool discard = false}) {
    if (_editor?.saving == true || (editorHasChanges && !discard)) return;
    _editor = null;
    _publish();
  }

  Future<void> saveEditor(ProfileEditSession session) async {
    if (!identical(_editor, session) || session.readOnly || session.saving) {
      return;
    }
    final submitted = session.text;
    session.saving = true;
    _publish();
    try {
      await saveProfile(
        profileId: session.id,
        rawYaml: submitted,
        expectedRawYaml: session.original,
      );
      session.original = submitted;
      if (identical(_editor, session) && session.text == submitted) {
        _editor = null;
      }
    } catch (error) {
      if (identical(_editor, session)) showToast(errorText(error));
    } finally {
      session.saving = false;
      _publish();
    }
  }

  // ---------------------------------------------------------------------------
  // Per-app proxy (Android)
  // ---------------------------------------------------------------------------

  Future<void> _loadInstalledApps() async {
    if (!isAndroid || settings.effectivePerAppMode == 'all') return;
    if (appsLoading || appsLoaded) return;
    appsLoading = true;
    _publish();
    try {
      installedApps = await AndroidVpnBridge.getInstalledApps();
      appsLoaded = true;
    } catch (_) {
      installedApps = [];
    } finally {
      appsLoading = false;
      _publish();
    }
  }

  Future<void> setPerAppMode(String mode) async {
    if (!isAndroid) return;
    if (!const ['all', 'whitelist', 'blacklist'].contains(mode)) return;
    if (settings.effectivePerAppMode == mode) return;
    settings.perAppProxy = mode != 'all';
    if (settings.perAppProxy) {
      settings.perAppMode = mode;
      if (settings.perAppSelected.isNotEmpty) {
        settings.perAppSelected = [];
        showToast('已切换为${mode == 'whitelist' ? '白名单' : '黑名单'}，已清空已选应用');
      }
      if (activeTab == 'perapp') unawaited(_loadInstalledApps());
    }
    await _persistSettings();
    _publish();
    _scheduleVpnApply();
  }

  Future<void> togglePerApp(String packageName) async {
    if (!isAndroid) return;
    final selected = settings.perAppSelected.toSet();
    if (selected.contains(packageName)) {
      selected.remove(packageName);
    } else {
      selected.add(packageName);
    }
    settings.perAppSelected = selected.toList();
    await _persistSettings();
    _publish();
    _scheduleVpnApply();
  }

  void _scheduleVpnApply() {
    if (!isAndroid || !proxyMasterOn || _closed) return;
    _perAppApplyTimer?.cancel();
    _perAppApplyTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_core.refreshPerAppRules());
    });
  }

  // ---------------------------------------------------------------------------
  // UI helpers
  // ---------------------------------------------------------------------------

  bool _needsProxyMetadata(String tab) =>
      tab == 'proxies' || tab == 'control' || tab == 'connections';

  void setTab(String tab) {
    if (activeTab == tab || hasProtectedDraft) return;
    _closeMobileSearch();
    activeTab = tab;
    if (isWeb && tab == 'profiles') unawaited(_web.sync());
    if (tab != 'profiles') _editor = null;
    _publish();
    if (_needsProxyMetadata(tab)) {
      unawaited(fetchProxies(silent: true));
    }
    if (tab == 'connections') unawaited(fetchConnections(silent: true));
    if (tab == 'perapp') unawaited(_loadInstalledApps());
  }

  void toggleTheme() {
    settings.darkMode = !settings.darkMode;
    _persistSettings();
    _publish();
  }

  Future<void> shutdown({bool fast = false}) async {
    if (isDesktopNative) _profiles.pauseWrites();
    _perAppApplyTimer?.cancel();
    try {
      await _core.shutdown(fast: fast);
    } catch (_) {
      if (isDesktopNative) _profiles.resumeWrites();
      rethrow;
    }
    _stopSession();
  }

  @override
  void dispose() {
    _disposed = true;
    _perAppApplyTimer?.cancel();
    _stopSession();
    _core.dispose();
    _exitMonitor.dispose();
    _traffic.dispose();
    connections.dispose();
    logs.dispose();
    toastNotifier.dispose();
    super.dispose();
  }
}
