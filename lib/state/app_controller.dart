import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../models/profile_catalog.dart';
import '../services/android_vpn.dart';
import '../services/key_value_store.dart';
import '../services/mihomo_api.dart';
import '../services/mihomo_stream_client.dart';
import '../services/platform_adapter.dart';
import '../services/subscription.dart';
import '../services/profile_file_picker.dart';
import '../domain/runtime_config.dart';
import '../utils/format.dart';
import 'core/core_launcher.dart';
import 'core/core_lifecycle.dart';
import 'core/core_session.dart';
import 'core/desktop_proxy.dart';
import 'features/settings_store.dart';
import 'features/connection_feed.dart';
import 'features/exit_ip_monitor.dart';
import 'features/log_store.dart';
import 'features/profile_library.dart';
import 'features/proxy_store.dart';
import 'features/traffic_store.dart';

class ToastData {
  ToastData(this.message, this.id);
  final String message;
  final int id;
}

class ProfileEditSession {
  ProfileEditSession.edit(this.profile, String? draft)
    : original = profile.rawYaml,
      initialText = draft ?? profile.rawYaml,
      readOnly = false,
      modified = draft != null && draft != profile.rawYaml;

  ProfileEditSession.preview(this.profile, this.initialText)
    : original = null,
      readOnly = true,
      modified = false;

  final Profile profile;
  String get id => profile.id;
  final String? original;
  final String initialText;
  final bool readOnly;
  bool modified;

  void textChanged(String text) => modified = text != original;
}

class AppController extends ChangeNotifier {
  AppController({
    KeyValueStore? storage,
    CoreTarget? target,
    CoreLauncher launcher = const CoreLauncher(),
    SystemProxyWriter writeProxy = PlatformAdapter.setSystemProxy,
    MihomoStreamClient? streams,
  }) : _storage = storage ?? KeyValueStore(),
       _streams = streams ?? MihomoStreamClient() {
    _settings = SettingsStore(_storage);
    _core = CoreLifecycle(
      target: target ?? CoreTarget.current,
      settings: _settings,
      profile: () => activeProfileOrNull,
      onChanged: _coreChanged,
      onWebProfiles: installWebProfiles,
      onError: showToast,
      launcher: launcher,
      writeProxy: writeProxy,
    );
    _exitMonitor = ExitIpMonitor(
      apiProvider: () => _api,
      canProbe: () => running && !_closed,
      probeDirect: () => _exitProbeDirect,
      onChanged: _publish,
      onToast: showToast,
    );
    _proxyStore = ProxyStore(
      apiProvider: () => _core.phase == CorePhase.running ? _api : null,
      modeProvider: () => settings.mode,
      activeProfile: () => activeProfileOrNull,
      onChanged: _publish,
      onToast: showToast,
      onProxySelected: () => _scheduleExitCheck(500),
    );
    connections = ConnectionFeed(
      apiProvider: () => _api,
      outboundTypes: () => _proxyStore.outboundTypes,
      onToast: showToast,
    );
    _profiles = ProfileLibrary(
      storage: _storage,
      applyActiveProfile: applyActiveProfile,
      commitRemote: isWeb ? commitWebProfile : null,
      fetch: isWeb
          ? (url) => SubscriptionFetcher.fetchFromServer(url)
          : SubscriptionFetcher.fetch,
      onChanged: _publish,
      onToast: showToast,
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
  String activeTab = 'control';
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
  bool get webNeedsLogin => _core.needsLogin;
  bool get running => _core.running;
  bool get connecting => _core.busy;
  String? get coreError => _core.error;
  String get coreVersion => _core.version;
  int mixedPort = 7890;
  bool _unifiedDelay = false;
  bool get unifiedDelay => _unifiedDelay;
  String lanIp = '—';
  ExitIpInfo? get exitIpInfo => _exitMonitor.info;
  bool get checkingExitIp => _exitMonitor.checking;
  String? get exitIpError => _exitMonitor.error;

  TrafficStore _traffic = TrafficStore();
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
  final MihomoStreamClient _streams;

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
  Timer? _connTimer;
  Timer? _proxyTimer;
  Timer? _perAppApplyTimer;
  bool _disposed = false;
  bool get _closed => _disposed || _core.closed;
  int _sessionId = 0;
  bool _readingProfiles = false;
  int _configRevision = 0;
  int? _networkRevision;
  int _pendingModeChanges = 0;

  Profile get activeProfile => activeProfileOrNull!;

  bool get supportsTun => isDesktopNative || isWeb;
  bool get supportsSystemProxy => isDesktopNative;
  bool get supportsProfiles => !isWeb || (running && !webNeedsLogin);

  /// Master proxy switch. On desktop the core daemon keeps running regardless
  /// of this switch; only traffic takeover (TUN / system proxy) is toggled.
  bool get proxyMasterOn => isAndroid ? _core.vpnActive : settings.proxyEnabled;
  bool get tunActive => isWeb
      ? settings.tunEnabled
      : (settings.proxyEnabled && settings.tunEnabled);
  bool get systemProxyActive =>
      settings.proxyEnabled && settings.systemProxyEnabled;
  bool get systemProxyMayBeActive => _core.systemProxyMayBeActive;
  bool get masterBusy => _core.busy;

  /// When the master proxy switch is off the system's real egress is direct,
  /// so exit detection should bypass the core's mixed proxy port.
  bool get _exitProbeDirect => !isWeb && !proxyMasterOn;

  int get leafNodeCount => _proxyStore.leafNodeCount;

  int? get coreProcessPid => _core.pid;

  ({int? nodes, bool loading}) profileNodeSummary(Profile profile) {
    final active = profile.id == activeProfileId;
    final live = active && running && _proxyStore.loaded;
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

  Future<void> initialize() async {
    await _storage.load();
    if (_closed) return;
    try {
      _settings.load();
    } on CoreException catch (error) {
      showToast(error.message);
    }
    mixedPort = settings.mixedPort;
    if (isWeb) {
      previewShell = _queryParam('shell');
    } else {
      _profiles.load();
      final ips = await PlatformAdapter.lanIPv4s();
      if (_closed) return;
      if (ips.isNotEmpty) lanIp = ips.first;
    }
    loaded = true;
    _publish();
    if (isWeb) {
      await connectWeb();
    } else {
      unawaited(_core.start(silent: true));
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

  Future<void> saveWindowSize(double width, double height) async {
    if (!loaded) return;
    final w = width.round();
    final h = height.round();
    if (w < 860 || h < 580) return;
    if (settings.windowWidth == w && settings.windowHeight == h) return;
    settings.windowWidth = w;
    settings.windowHeight = h;
    await _persistSettings();
  }

  Future<PickedProfileFile?> pickProfileFile() => ProfileFilePicker.pick();

  Future<void> startLocal({bool silent = false}) async {
    if (isDesktopNative) await _core.start(silent: silent);
  }

  Future<void> stopLocal({bool disableSystemProxy = true}) async {
    if (!isDesktopNative) return;
    await _core.stop(disableSystemProxy: disableSystemProxy);
    _proxyStore.clearGroups();
    _publish();
  }

  Future<void> connectWeb() async {
    if (isWeb) await _core.start();
  }

  Future<void> reconnect() => _core.start();

  void _coreChanged() {
    if (_closed) return;
    final api = _core.api;
    if (_api != null &&
        (!identical(_api, api) ||
            _core.phase == CorePhase.reconfiguring && isAndroid)) {
      _stopSession();
    }
    if (!supportsProfiles && !_core.reconnecting) {
      _editor = null;
      if (isWeb && (_profiles.revision != null || profiles.isNotEmpty)) {
        _profiles.disconnect(clear: true);
      }
    }
    if (_core.phase == CorePhase.stopping && api == null) {
      _resetRuntimeState(keepProxies: isDesktopNative);
    }
    if (_core.phase == CorePhase.running && api != null && _api == null) {
      _api = api;
      mixedPort = settings.mixedPort;
      _unifiedDelay = !isWeb && runtimeUnifiedDelay(activeProfileOrNull);
      logs.addSystem(
        'Mihomo 内核已启动 (${coreVersion.isEmpty ? '未知版本' : coreVersion})',
      );
      logs.addSystem('已加载配置：${activeProfileOrNull?.name ?? '无配置文件'}');
      _startStreams();
      _startTimers();
      unawaited(_refreshSession());
    }
    _publish();
  }

  Future<void> _refreshSession() async {
    final session = _sessionId;
    await Future.wait([
      fetchConfigs(silent: true),
      _refreshInfo(),
      fetchProxies(silent: true),
      fetchConnections(silent: true),
    ]);
    if (session != _sessionId || _closed) return;
    _publish();
    unawaited(_exitMonitor.autoCheck());
  }

  void _resetRuntimeState({bool keepProxies = false}) {
    _traffic = TrafficStore();
    if (!keepProxies) _proxyStore.clearGroups();
    _exitMonitor.clear();
  }

  Future<void> togglePower() => toggleMasterProxy();

  Future<void> toggleMasterProxy() async {
    if (isWeb || masterBusy) return;
    await _core.toggleMaster();
    if (isDesktopNative) _scheduleExitCheck();
  }

  void _syncModeAndPort(Map<String, dynamic> configs, {bool syncMode = true}) {
    final mode = configs['mode'];
    if (syncMode &&
        mode is String &&
        const ['rule', 'global', 'direct'].contains(mode) &&
        settings.mode != mode) {
      settings.mode = mode;
      _proxyStore.syncActiveGroupForMode();
    }
    _syncMixedPort(configs['mixed-port']);
    _unifiedDelay = configs['unified-delay'] == true;
  }

  void _syncMixedPort(Object? value) {
    // On Web, zero means the shared server deliberately disabled this listener.
    if (value is int && (value > 0 || isWeb && value == 0)) mixedPort = value;
  }

  Future<void> fetchConfigs({bool silent = false}) async {
    final revision = ++_configRevision;
    final api = _api;
    if (api == null) return;
    final wasMode = settings.mode;
    final wasTun = settings.tunEnabled;
    try {
      final configs = await api.getConfigs();
      if (revision != _configRevision || _closed || masterBusy) return;
      _syncModeAndPort(configs, syncMode: _pendingModeChanges == 0);
      final tun = configs['tun'];
      if (tun is Map && !isAndroid) {
        final actual = tun['enable'] == true;
        if (actual != settings.tunEnabled) {
          settings.tunEnabled = actual;
        }
      }
      if (wasMode != settings.mode || wasTun != settings.tunEnabled) {
        await _persistSettings();
      }
      _publish();
    } catch (e) {
      if (!silent && revision == _configRevision) showToast(errorText(e));
    }
  }

  Future<void> _refreshInfo() async {
    final session = _sessionId;
    final api = _api;
    if (api == null) return;
    try {
      final info = await api.getCxInfo();
      if (session != _sessionId || _closed) return;
      if (info != null) {
        final lans =
            (info['lanIps'] as List?)?.whereType<String>().toList() ?? [];
        if (lans.isEmpty && !isWeb) {
          final ips = await PlatformAdapter.lanIPv4s();
          if (session != _sessionId || _closed) return;
          _applyCoreInfo(info, localIps: ips);
        } else {
          _applyCoreInfo(info);
        }
      } else if (!isWeb) {
        final ips = await PlatformAdapter.lanIPv4s();
        if (session != _sessionId || _closed) return;
        final previous = lanIp;
        lanIp = ips.isNotEmpty ? ips.first : '—';
        if (lanIp != previous) _publish();
      }
    } catch (_) {}
  }

  void _applyCoreInfo(Map<String, dynamic> info, {List<String>? localIps}) {
    final previousLan = lanIp;
    final previousPort = mixedPort;
    final lans = (info['lanIps'] as List?)?.whereType<String>().toList() ?? [];
    if (lans.isNotEmpty) {
      lanIp = lans.first;
    } else if (localIps != null) {
      lanIp = localIps.isNotEmpty ? localIps.first : '—';
    } else if (info.containsKey('lanIps')) {
      lanIp = '—';
    }
    _syncMixedPort(info['mixedPort']);
    if (lanIp != previousLan || mixedPort != previousPort) _publish();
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
    unawaited(_refreshInfo());
    unawaited(fetchConnections(silent: true));
    _scheduleExitCheck(300);
  }

  // ---------------------------------------------------------------------------
  // Streams & timers
  // ---------------------------------------------------------------------------

  void _startStreams() {
    final api = _api!;
    _streams.start(
      trafficUri: api.wsUri('/traffic'),
      logsUri: api.wsUri('/logs', {'level': 'info'}),
      networkUri: api.wsUri('/cx/network'),
      onTraffic: (event) {
        if (_traffic.accept(event)) _publish();
      },
      onLog: logs.accept,
      onNetwork: _onNetworkEvent,
    );
  }

  void _startTimers() {
    _stopTimers();
    _connTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (running) unawaited(fetchConnections(silent: true));
    });
    _proxyTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (isWeb && running) unawaited(_syncWebProfiles());
      if (running && _needsProxyMetadata(activeTab)) {
        unawaited(fetchProxies(silent: true));
      }
    });
  }

  void _stopTimers() {
    _connTimer?.cancel();
    _proxyTimer?.cancel();
    _connTimer = null;
    _proxyTimer = null;
  }

  void _stopSession() {
    _sessionId++;
    _readingProfiles = false;
    if (isWeb) _profiles.disconnect(clear: !_core.reconnecting);
    _configRevision++;
    _api = null;
    _networkRevision = null;
    _unifiedDelay = false;
    _exitMonitor.invalidate();
    _streams.stop();
    _stopTimers();
    _proxyStore.invalidate();
    connections.reset();
  }

  Future<void> setMode(String mode) async {
    if (!const ['rule', 'global', 'direct'].contains(mode)) return;
    _pendingModeChanges++;
    try {
      await _core.setMode(mode);
    } finally {
      _pendingModeChanges--;
      _configRevision++;
    }
    if (_closed || settings.mode != mode) return;
    _proxyStore.syncActiveGroupForMode();
    _scheduleExitCheck(500);
    _publish();
  }

  Future<void> setTun(bool value) async {
    if (isAndroid || masterBusy) return;
    _configRevision++;
    await _core.setTun(value, onConfigs: _syncModeAndPort);
    _scheduleExitCheck();
  }

  Future<void> setSystemProxy(bool value) async {
    if (masterBusy) return;
    await _core.setSystemProxy(value);
    _scheduleExitCheck();
  }

  void _scheduleExitCheck([int delayMs = 450]) {
    if (!_closed && running) _exitMonitor.schedule(delayMs);
  }

  Future<void> checkExitIp({bool silent = false}) =>
      _exitMonitor.check(silent: silent);

  // ---------------------------------------------------------------------------
  // Proxies
  // ---------------------------------------------------------------------------

  Future<void> fetchProxies({bool silent = false}) =>
      _proxyStore.fetch(silent: silent);

  void selectGroup(String name) => _proxyStore.selectGroup(name);

  void setProxySearch(String value) => _proxyStore.setSearch(value);

  void toggleProxySort() => _proxyStore.toggleSort();

  Future<void> selectNode(String nodeName) => _proxyStore.selectNode(nodeName);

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
  }

  Future<void> _syncWebProfiles() async {
    final api = _api;
    final revision = _profiles.revision;
    if (api == null || revision == null || _readingProfiles || masterBusy) {
      return;
    }
    _readingProfiles = true;
    final session = _sessionId;
    try {
      final catalog = await api.getProfiles(revision: revision);
      if (_closed || session != _sessionId || catalog == null) return;
      final previous = activeProfileOrNull;
      if (!await _profiles.acceptRemote(catalog, revision)) return;
      if (_closed || session != _sessionId) return;
      final active = activeProfileOrNull;
      if (previous?.id == active?.id && previous?.rawYaml == active?.rawYaml) {
        return;
      }
      _proxyStore.invalidate();
      await Future.wait([
        fetchConfigs(silent: true),
        fetchProxies(silent: true),
      ]);
    } on ApiException catch (error) {
      if (session == _sessionId &&
          error.statusCode != null &&
          error.statusCode != 401) {
        showToast(errorText(error));
      }
    } finally {
      if (session == _sessionId) _readingProfiles = false;
    }
  }

  @protected
  Future<String> commitWebProfile(ProfileChange change, Profile? active) async {
    final session = _sessionId;
    try {
      final revision = await _core.commitWebProfile(change, (live) {
        _syncModeAndPort(live);
        final tun = live['tun'];
        if (tun is Map) settings.tunEnabled = tun['enable'] == true;
        return _runtimeYaml(active, active: true);
      });
      if (change.apply && session == _sessionId && running) {
        _proxyStore.invalidate();
        _scheduleExitCheck(400);
        unawaited(fetchConfigs(silent: true));
        unawaited(fetchProxies(silent: true));
      }
      return revision;
    } on ApiException catch (error) {
      if (error.statusCode == 409 && session == _sessionId) {
        unawaited(_syncWebProfiles());
      }
      rethrow;
    }
  }

  Future<void> selectProfile(String id) => _profiles.select(id);

  String _runtimeYaml(Profile? profile, {bool active = false}) {
    final useLivePort =
        isWeb ||
        running && (active || profile != null && profile.id == activeProfileId);
    return buildRuntimeConfig(
      profile: profile,
      settings: settings,
      mixedPort: useLivePort ? mixedPort : null,
      isAndroid: isAndroid,
    );
  }

  Future<void> applyActiveProfile() async {
    _configRevision++;
    final session = _sessionId;
    final previousTypes = _proxyStore.outboundTypes;
    _proxyStore.invalidate();
    try {
      await _core.applyConfig(
        () => _runtimeYaml(activeProfileOrNull, active: true),
      );
    } catch (_) {
      // A rejected reload leaves the old outbounds live.
      if (session == _sessionId && running) {
        _proxyStore.outboundTypes = previousTypes;
      }
      rethrow;
    }
    _unifiedDelay = runtimeUnifiedDelay(activeProfileOrNull);
    if (_closed || !running || isAndroid) return;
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
    if (editingProfileId == id) _editor = null;
    await _profiles.delete(id);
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
    if (editorHasChanges) {
      showToast('编辑器有未保存的修改，请先保存或返回');
      return;
    }
    _editor = session;
    _closeMobileSearch();
    activeTab = 'profiles';
    _publish();
  }

  void closeEditor() {
    _editor = null;
    _publish();
  }

  // ---------------------------------------------------------------------------
  // Per-app proxy (Android)
  // ---------------------------------------------------------------------------

  Future<void> loadInstalledApps({bool force = false}) async {
    if (!isAndroid) return;
    if (appsLoading || (appsLoaded && !force)) return;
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
    final previous = settings.effectivePerAppMode;
    if (previous == mode) return;
    if (mode == 'all') {
      settings.perAppProxy = false;
      await _persistSettings();
      _publish();
      _scheduleVpnApply();
      return;
    }
    settings.perAppProxy = true;
    settings.perAppMode = mode;
    if (settings.perAppSelected.isNotEmpty) {
      settings.perAppSelected = [];
      showToast('已切换为${mode == 'whitelist' ? '白名单' : '黑名单'}，已清空已选应用');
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
    if (activeTab == tab) return;
    _closeMobileSearch();
    activeTab = tab;
    if (isWeb && tab == 'profiles') unawaited(_syncWebProfiles());
    if (tab != 'profiles') _editor = null;
    _publish();
    if (_needsProxyMetadata(tab)) {
      unawaited(fetchProxies(silent: true));
    }
    if (tab == 'connections') unawaited(fetchConnections(silent: true));
    if (tab == 'perapp') unawaited(loadInstalledApps());
  }

  void toggleTheme() {
    settings.darkMode = !settings.darkMode;
    _persistSettings();
    _publish();
  }

  Future<void> shutdown({bool fast = false}) async {
    _perAppApplyTimer?.cancel();
    await _core.shutdown(fast: fast);
    _stopSession();
  }

  @override
  void dispose() {
    _disposed = true;
    _perAppApplyTimer?.cancel();
    _stopSession();
    _core.dispose();
    _exitMonitor.dispose();
    connections.dispose();
    logs.dispose();
    toastNotifier.dispose();
    super.dispose();
  }
}
