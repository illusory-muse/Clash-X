import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/models.dart';
import '../services/android_vpn.dart';
import '../services/key_value_store.dart';
import '../services/mihomo_api.dart';
import '../services/mihomo_stream_client.dart';
import '../domain/restart_backoff.dart';
import '../services/platform_adapter.dart';
import '../services/profile_file_picker.dart';
import '../domain/runtime_config.dart';
import '../utils/format.dart';
import 'features/android_core_session.dart';
import 'features/connection_feed.dart';
import 'features/exit_ip_monitor.dart';
import 'features/log_store.dart';
import 'features/profile_library.dart';
import 'features/proxy_store.dart';

class ToastData {
  ToastData(this.message, this.id);
  final String message;
  final int id;
}

class AppController extends ChangeNotifier {
  AppController() {
    _exitMonitor = ExitIpMonitor(
      apiProvider: () => _api,
      canProbe: () => running && !_shuttingDown,
      probeDirect: () => _exitProbeDirect,
      onChanged: notifyListeners,
      onToast: showToast,
      describeError: _errorText,
    );
    _proxyStore = ProxyStore(
      apiProvider: () => _api,
      runningProvider: () => running,
      modeProvider: () => settings.mode,
      activeRawYamlProvider: () => activeProfileOrNull?.rawYaml,
      onChanged: notifyListeners,
      onToast: showToast,
      describeError: _errorText,
      onProxySelected: () => _scheduleExitCheck(500),
    );
    _connectionFeed = ConnectionFeed(
      apiProvider: () => _api,
      onChanged: notifyListeners,
      onToast: showToast,
      describeError: _errorText,
    );
    _streams = MihomoStreamClient();
    _profiles = ProfileLibrary(
      storage: _storage,
      settingsProvider: () => settings,
      runningProvider: () => running,
      isAndroidProvider: () => isAndroid,
      androidFdProvider: () => _androidFd,
      applyActiveProfile: applyActiveProfile,
      onChanged: notifyListeners,
      onToast: showToast,
      describeError: _errorText,
      onRefreshProxies: () => unawaited(fetchProxies(silent: true)),
    );
  }

  static const _settingsKey = 'cx_settings_v1';

  final KeyValueStore _storage = KeyValueStore();
  late AppSettings settings;
  late final ProfileLibrary _profiles;

  List<Profile> get profiles => _profiles.profiles;
  set profiles(List<Profile> value) => _profiles.profiles = value;
  String get activeProfileId => _profiles.activeProfileId;
  set activeProfileId(String value) => _profiles.activeProfileId = value;
  Set<String> get updatingProfiles => _profiles.updatingProfiles;
  Profile? get activeProfileOrNull => _profiles.activeProfileOrNull;

  bool loaded = false;
  String? previewShell;
  final bool isWeb = kIsWeb;
  bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get isDesktopNative =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);

  // Navigation / UI state
  String activeTab = 'control';
  String? editingProfileId;
  bool editingOverride = false;
  final ValueNotifier<ToastData?> toastNotifier = ValueNotifier(null);
  int _toastSeq = 0;

  // Backend / core state
  MihomoApi? _api;
  String _secret = '';
  String _controllerAddr = '';
  bool _localMode = false;
  bool _elevated = false;
  String _dataDir = '';
  int _androidFd = 0;
  bool webNeedsLogin = false;

  bool running = false;
  bool connecting = false;
  bool _stopping = false;
  String? coreError;
  String coreVersion = '';
  DateTime? startedAt;
  int mixedPort = 7890;
  String lanIp = '—';
  ExitIpInfo? get exitIpInfo => _exitMonitor.info;
  bool get checkingExitIp => _exitMonitor.checking;
  String? get exitIpError => _exitMonitor.error;

  // Traffic
  int upSpeed = 0;
  int downSpeed = 0;
  int upTotal = 0;
  int downTotal = 0;
  List<int> downHistory = List<int>.filled(20, 0);
  List<int> upHistory = List<int>.filled(20, 0);

  // Feature state
  late final ExitIpMonitor _exitMonitor;
  late final ProxyStore _proxyStore;
  late final ConnectionFeed _connectionFeed;
  final LogStore _logStore = LogStore();
  late final MihomoStreamClient _streams;
  final RestartBackoff _restartBackoff = RestartBackoff();
  AndroidCoreSession? _androidSession;

  List<ProxyGroup> get proxyGroups => _proxyStore.groups;
  set proxyGroups(List<ProxyGroup> value) => _proxyStore.groups = value;
  String get activeGroup => _proxyStore.activeGroup;
  set activeGroup(String value) => _proxyStore.activeGroup = value;
  String get proxySearch => _proxyStore.search;
  bool get proxySortLatency => _proxyStore.sortLatency;
  bool get testingLatency => _proxyStore.testingLatency;
  bool isLatencyPending(String nodeName) =>
      _proxyStore.isLatencyPending(nodeName);

  List<ConnectionItem> get connections => _connectionFeed.items;
  String get connFilter => _connectionFeed.filter;
  String get connSearch => _connectionFeed.search;

  List<LogEntry> get logs => _logStore.entries;
  String get logFilter => _logStore.filter;
  bool get logPaused => _logStore.paused;

  // Per-app proxy
  List<InstalledApp> installedApps = [];
  bool appsLoading = false;
  bool appsLoaded = false;

  // Internal plumbing
  Timer? _connTimer;
  Timer? _proxyTimer;
  Timer? _healthTimer;
  Timer? _perAppApplyTimer;
  Timer? _supervisorTimer;
  Timer? _logNotifyTimer;
  bool _shuttingDown = false;
  bool _disposed = false;
  bool _masterSwitching = false;
  int _healthFails = 0;

  Profile get activeProfile => activeProfileOrNull!;

  bool get supportsTun => isDesktopNative || isWeb;
  bool get supportsSystemProxy => isDesktopNative;
  bool get supportsProfiles => true;

  /// Master proxy switch. On desktop the core daemon keeps running regardless
  /// of this switch; only traffic takeover (TUN / system proxy) is toggled.
  bool get proxyMasterOn => settings.proxyEnabled;
  bool get tunActive => isWeb
      ? settings.tunEnabled
      : (settings.proxyEnabled && settings.tunEnabled);
  bool get systemProxyActive =>
      settings.proxyEnabled && settings.systemProxyEnabled;
  bool get masterBusy => _masterSwitching || connecting;

  /// When the master proxy switch is off the system's real egress is direct,
  /// so exit detection should bypass the core's mixed proxy port.
  bool get _exitProbeDirect => !isWeb && !proxyMasterOn;

  int get leafNodeCount => _proxyStore.leafNodeCount;

  int? get coreProcessPid => PlatformAdapter.corePid(_controllerAddr);

  /// The built-in GLOBAL group is only meaningful in global mode; there it
  /// leads the list so it is the default/first tab.
  List<ProxyGroup> get visibleProxyGroups => _proxyStore.visibleGroups;

  ProxyGroup? get currentGroup => _proxyStore.currentGroup;

  void showToast(String message) {
    _toastSeq++;
    toastNotifier.value = ToastData(message, _toastSeq);
  }

  // ---------------------------------------------------------------------------
  // Initialization & persistence
  // ---------------------------------------------------------------------------

  Future<void> initialize() async {
    await _storage.load();
    try {
      final rawSettings = _storage.getString(_settingsKey);
      settings = rawSettings == null
          ? AppSettings()
          : AppSettings.fromJson(
              Map<String, dynamic>.from(jsonDecode(rawSettings) as Map),
            );
    } catch (_) {
      settings = AppSettings();
    }
    _profiles.load();
    mixedPort = settings.mixedPort;
    await _profiles.persist();
    await _persistSettings();

    if (isWeb) {
      previewShell = _queryParam('shell');
      loaded = true;
      notifyListeners();
      await connectWeb();
      return;
    }

    try {
      final ips = await PlatformAdapter.lanIPv4s();
      if (ips.isNotEmpty) lanIp = ips.first;
    } catch (_) {}

    if (isAndroid) {
      loaded = true;
      notifyListeners();
      unawaited(_ensureAndroidCore());
      return;
    }

    PlatformAdapter.onCoreExit = _onCoreProcessExit;
    loaded = true;
    notifyListeners();
    unawaited(startLocal(silent: true));
  }

  void _onCoreProcessExit(String controller) {
    if (_shuttingDown || _stopping || _masterSwitching) return;
    if (isWeb || isAndroid) return;
    if (controller != _controllerAddr) return;
    _handleLostConnection('内核意外退出，正在自动重启…');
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
    await _storage.setString(_settingsKey, jsonEncode(settings.toJson()));
  }

  Future<void> saveWindowSize(double width, double height) async {
    final w = width.round();
    final h = height.round();
    if (w < 860 || h < 580) return;
    if (settings.windowWidth == w && settings.windowHeight == h) return;
    settings.windowWidth = w;
    settings.windowHeight = h;
    await _persistSettings();
  }

  Future<PickedProfileFile?> pickProfileFile() => ProfileFilePicker.pick();

  String _randomSecret() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(24, (_) => rnd.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  // ---------------------------------------------------------------------------
  // Core lifecycle: local desktop sidecar
  // ---------------------------------------------------------------------------

  Future<void> startLocal({bool silent = false}) async {
    if (isWeb || isAndroid) return;
    if (running || connecting || _shuttingDown) return;
    connecting = true;
    coreError = null;
    notifyListeners();
    final wantTun = settings.proxyEnabled && settings.tunEnabled;
    try {
      await _launchLocal(elevated: wantTun);
      _restartBackoff.reset();
      _supervisorTimer?.cancel();
      _supervisorTimer = null;
    } catch (e) {
      if (wantTun) {
        // Elevation was denied or TUN failed: fall back to running without TUN.
        final firstError = _errorText(e);
        settings.tunEnabled = false;
        await _persistSettings();
        try {
          await _launchLocal(elevated: false);
          _restartBackoff.reset();
          if (!silent) {
            showToast('$firstError，已以普通模式启动（未启用 TUN）');
          }
        } catch (fallbackError) {
          _failStart(_errorText(fallbackError));
          _scheduleSupervisorRestart();
        }
      } else {
        _failStart(_errorText(e));
        _scheduleSupervisorRestart();
      }
    }
  }

  void _scheduleSupervisorRestart() {
    if (_shuttingDown || isWeb || isAndroid) return;
    _supervisorTimer?.cancel();
    _supervisorTimer = Timer(_restartBackoff.nextDelay(), () {
      if (_shuttingDown || running || connecting) return;
      unawaited(startLocal(silent: true));
    });
  }

  Future<int> _ensureUsableMixedPort() async {
    final preferred = settings.mixedPort;
    if (await PlatformAdapter.isPortFree(preferred)) {
      mixedPort = preferred;
      return preferred;
    }
    final replacement = await PlatformAdapter.pickFreePort();
    if (replacement > 0) {
      settings.mixedPort = replacement;
      mixedPort = replacement;
      await _persistSettings();
      showToast('本地端口 $preferred 已被占用，已自动改用 $replacement');
      return replacement;
    }
    return preferred;
  }

  String _errorText(Object e) {
    final text = e.toString();
    if (text.startsWith('Exception: ')) return text.substring(11);
    return text;
  }

  void _failStart(String message) {
    running = false;
    connecting = false;
    coreError = message;
    _api = null;
    notifyListeners();
    showToast(message);
  }

  Future<void> _launchLocal({required bool elevated}) async {
    final binary = await PlatformAdapter.findCoreBinary();
    if (binary == null) {
      throw CoreException('找不到内核程序 clashx-core，请先构建内核或重新安装 Clash-X');
    }
    _dataDir = await PlatformAdapter.appDataDir();
    final regularHome = p.join(_dataDir, 'core');
    final separateElevated = elevated && !PlatformAdapter.elevatedUsesSameHome;
    final home = separateElevated
        ? p.join(_dataDir, 'core-elevated')
        : regularHome;
    final seedHome = separateElevated ? regularHome : '';
    final runtimePath = separateElevated
        ? p.join(_dataDir, 'runtime-elevated.yaml')
        : p.join(home, 'runtime.yaml');
    await PlatformAdapter.ensureDir(home);

    final port = await PlatformAdapter.pickFreePort();
    if (port <= 0) throw CoreException('无法分配本地控制端口');
    await _ensureUsableMixedPort();
    final controller = '127.0.0.1:$port';
    final secret = _randomSecret();
    final baseUrl = 'http://$controller';

    final yaml = buildRuntimeConfig(
      profile: activeProfileOrNull,
      settings: settings,
      isAndroid: false,
    );
    await PlatformAdapter.writeText(runtimePath, yaml);

    await PlatformAdapter.launchCore(
      homeDir: home,
      configPath: runtimePath,
      controller: controller,
      secret: secret,
      elevated: elevated,
      seedHome: seedHome,
    );

    final api = MihomoApi(baseUrl: baseUrl, secret: secret);
    final version = await _waitReady(
      api,
      controller,
      secret,
      elevated: elevated,
    );
    if (elevated) {
      // Mihomo's REST API starts listening slightly before the TUN adapter and
      // its routes finish initializing. Wait for TUN to actually come up so the
      // first config refresh does not overwrite the toggle back to "off".
      await _waitForTunState(api, controller, secret, expected: true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    _api = api;
    _secret = secret;
    _controllerAddr = controller;
    _elevated = elevated;
    _localMode = true;
    coreVersion = version;
    await _onConnected(isAndroidStart: false);
  }

  Future<String> _waitReady(
    MihomoApi api,
    String controller,
    String secret, {
    bool elevated = false,
    Duration? timeout,
  }) async {
    final limit = timeout ?? Duration(seconds: elevated ? 55 : 25);
    final deadline = DateTime.now().add(limit);
    Object? lastError;
    while (DateTime.now().isBefore(deadline)) {
      try {
        final version = await api.getVersion().timeout(
          const Duration(seconds: 2),
        );
        return version;
      } catch (e) {
        lastError = e;
      }
      final exitCode = PlatformAdapter.coreExitCode(controller);
      if (exitCode != null) {
        final output = PlatformAdapter.coreOutput(controller);
        final detail = _extractCoreError(output);
        await PlatformAdapter.stopCore(
          controller: controller,
          secret: secret,
          elevated: elevated,
        );
        throw CoreException(detail ?? '内核启动失败（退出码 $exitCode）');
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    await PlatformAdapter.stopCore(
      controller: controller,
      secret: secret,
      elevated: elevated,
    );
    final output = PlatformAdapter.coreOutput(controller);
    final detail = _extractCoreError(output);
    if (detail != null) throw CoreException(detail);
    if (elevated) {
      throw CoreException('内核启动超时（若弹出管理员授权窗口，请完成授权后重试）');
    }
    throw CoreException('内核启动超时：${lastError ?? '无响应'}');
  }

  Future<void> _waitForTunState(
    MihomoApi api,
    String controller,
    String secret, {
    required bool expected,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final deadline = DateTime.now().add(timeout);
    Object? lastError;
    while (DateTime.now().isBefore(deadline)) {
      try {
        final configs = await api.getConfigs().timeout(
          const Duration(seconds: 2),
        );
        final tun = configs['tun'];
        if (tun is Map && (tun['enable'] == true) == expected) return;
      } catch (e) {
        lastError = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    await PlatformAdapter.stopCore(
      controller: controller,
      secret: secret,
      elevated: true,
    );
    if (expected) {
      throw CoreException(
        'TUN 启动失败：内核未能启用虚拟网卡${lastError == null ? '' : '（$_errorText(lastError)）'}',
      );
    }
    throw CoreException(
      'TUN 关闭失败：内核未能关闭虚拟网卡${lastError == null ? '' : '（$_errorText(lastError)）'}',
    );
  }

  String? _extractCoreError(String? output) {
    if (output == null || output.trim().isEmpty) return null;
    final lines = output.split('\n');
    for (final line in lines.reversed) {
      final trimmed = line.trim();
      if (trimmed.startsWith('INIT_ERROR:')) {
        return trimmed.substring('INIT_ERROR:'.length).trim();
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Core lifecycle: Android VPN
  // ---------------------------------------------------------------------------

  Future<void> _ensureAndroidCore() async {
    if (!isAndroid || running || connecting) return;
    connecting = true;
    coreError = null;
    notifyListeners();
    try {
      _dataDir = await PlatformAdapter.appDataDir();
      final home = p.join(_dataDir, 'core');
      await PlatformAdapter.ensureDir(home);
      final port = await PlatformAdapter.pickFreePort();
      if (port <= 0) throw CoreException('无法分配本地控制端口');
      await _ensureUsableMixedPort();
      final controller = '127.0.0.1:$port';
      final secret = _randomSecret();
      final baseUrl = 'http://$controller';
      final runtimePath = p.join(home, 'runtime.yaml');
      final yaml = buildRuntimeConfig(
        profile: activeProfileOrNull,
        settings: settings,
        isAndroid: true,
        androidFd: 0,
      );
      await PlatformAdapter.writeText(runtimePath, yaml);
      final beforeStart = await AndroidVpnBridge.getState();
      final api = MihomoApi(baseUrl: baseUrl, secret: secret);
      final session = AndroidCoreSession(
        homeDir: home,
        runtimePath: runtimePath,
        controller: controller,
        secret: secret,
        api: api,
      );
      _androidSession = session;
      await session.startLocal(
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );
      final version = await session.waitReady(
        expectVpn: false,
        afterGeneration: beforeStart.generation,
      );
      final state = await session.getState();
      _androidFd = state.vpnActive ? state.fd : 0;
      _api = api;
      _secret = secret;
      _controllerAddr = controller;
      _elevated = false;
      _localMode = true;
      coreVersion = version;
      await _onConnected(isAndroidStart: true);
      if (settings.proxyEnabled) {
        unawaited(_switchAndroidVpn(true));
      }
    } catch (e) {
      final message = _errorText(e);
      running = false;
      connecting = false;
      coreError = message;
      _api = null;
      notifyListeners();
      showToast(message);
    }
  }

  Future<void> _switchAndroidVpn(bool enable) async {
    if (!isAndroid) return;
    if (_masterSwitching) return;
    final existingApi = _api;
    if (existingApi == null ||
        _controllerAddr.isEmpty ||
        _androidSession == null) {
      if (!enable) {
        settings.proxyEnabled = false;
        await _persistSettings();
        notifyListeners();
        return;
      }
      settings.proxyEnabled = true;
      await _persistSettings();
      await _ensureAndroidCore();
      return;
    }
    final initialState = await AndroidVpnBridge.getState();
    if (settings.proxyEnabled == enable &&
        initialState.vpnActive == enable &&
        initialState.started) {
      return;
    }
    _masterSwitching = true;
    try {
      if (enable) {
        final granted = await AndroidVpnBridge.prepareVpn();
        if (!granted) {
          showToast('需要授予 VPN 权限才能开启');
          return;
        }
      }
      settings.proxyEnabled = enable;
      await _persistSettings();
      connecting = true;
      coreError = null;
      notifyListeners();
      final api = existingApi;
      final session = _androidSession!;
      await session.setVpnEnabled(
        enable,
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );
      final version = await session.waitReady(
        expectVpn: enable,
        afterGeneration: initialState.generation,
      );
      final state = await session.getState();
      _api = api;
      coreVersion = version;
      _androidFd = state.vpnActive ? state.fd : 0;
      running = true;
      connecting = false;
      coreError = null;
      notifyListeners();
      await fetchConfigs(silent: true);
      await _refreshInfo();
      await fetchProxies(silent: true);
      unawaited(_autoCheckExitIp());
    } catch (e) {
      final message = _errorText(e);
      final state = await AndroidVpnBridge.getState();
      settings.proxyEnabled = state.started && state.vpnActive;
      await _persistSettings();
      if (state.running && state.started) {
        running = true;
        connecting = false;
        _androidFd = state.vpnActive ? state.fd : 0;
        coreError = null;
      } else {
        running = false;
        connecting = false;
        coreError = message;
      }
      notifyListeners();
      showToast(message);
    } finally {
      _masterSwitching = false;
      notifyListeners();
    }
  }

  Future<void> stopAndroid() async {
    _stopSession();
    try {
      final session = _androidSession;
      if (session != null) {
        await session.stop();
      } else {
        await AndroidVpnBridge.stopVpn();
      }
    } catch (_) {}
    _androidSession = null;
    _androidFd = 0;
    running = false;
    connecting = false;
    coreError = null;
    _api = null;
    _secret = '';
    _controllerAddr = '';
    settings.proxyEnabled = false;
    _resetRuntimeState();
    notifyListeners();
  }

  Future<void> stopLocal({bool disableSystemProxy = true}) async {
    if (!running && !connecting && !_localMode) return;
    if (_stopping) return;
    _stopping = true;
    final elevated = _elevated;
    final controller = _controllerAddr;
    final secret = _secret;
    final port = mixedPort;
    _stopSession();
    if (disableSystemProxy && settings.systemProxyEnabled && isDesktopNative) {
      try {
        await PlatformAdapter.setSystemProxy(
          enable: false,
          host: '127.0.0.1',
          port: port,
        );
      } catch (_) {}
      settings.systemProxyEnabled = false;
      await _persistSettings();
    }
    try {
      if (controller.isNotEmpty) {
        await PlatformAdapter.stopCore(
          controller: controller,
          secret: secret,
          elevated: elevated,
        );
      }
    } catch (_) {}
    _localMode = false;
    _elevated = false;
    running = false;
    connecting = false;
    coreError = null;
    _api = null;
    _secret = '';
    _controllerAddr = '';
    _resetRuntimeState();
    _stopping = false;
    notifyListeners();
  }

  void _resetRuntimeState({bool keepProxies = false}) {
    upSpeed = 0;
    downSpeed = 0;
    upTotal = 0;
    downTotal = 0;
    downHistory = List<int>.filled(20, 0);
    upHistory = List<int>.filled(20, 0);
    _connectionFeed.reset();
    if (!keepProxies) _proxyStore.clearGroups();
    _exitMonitor.clear();
    startedAt = null;
    _healthFails = 0;
  }

  Future<void> togglePower() async {
    if (isWeb) return;
    await toggleMasterProxy();
  }

  Future<void> toggleMasterProxy() async {
    if (isWeb || _masterSwitching) return;
    if (isAndroid) {
      await _switchAndroidVpn(!settings.proxyEnabled);
      return;
    }
    _masterSwitching = true;
    try {
      if (settings.proxyEnabled) {
        await _disableMasterProxy();
      } else {
        await _enableMasterProxy();
      }
    } finally {
      _masterSwitching = false;
      notifyListeners();
    }
  }

  Future<void> _disableMasterProxy() async {
    if (!settings.proxyEnabled) return;
    final wasTun = settings.tunEnabled;
    final wasSys = settings.systemProxyEnabled;
    settings.resumeTunEnabled = wasTun;
    settings.resumeSystemProxyEnabled = wasSys;
    if (wasSys && isDesktopNative) {
      try {
        await PlatformAdapter.setSystemProxy(
          enable: false,
          host: '127.0.0.1',
          port: mixedPort,
        );
      } catch (_) {}
    }
    settings.proxyEnabled = false;
    settings.tunEnabled = false;
    settings.systemProxyEnabled = false;
    await _persistSettings();
    notifyListeners();
    if (wasTun) {
      connecting = true;
      notifyListeners();
      try {
        await _restartLocalCore(elevated: false);
      } catch (e) {
        _failStart(_errorText(e));
        _scheduleSupervisorRestart();
      }
    } else {
    }
    _scheduleExitCheck();
  }

  Future<void> _enableMasterProxy() async {
    var wantTun = settings.resumeTunEnabled && supportsTun;
    var wantSys = settings.resumeSystemProxyEnabled && supportsSystemProxy;
    if (!wantTun && !wantSys) {
      if (supportsSystemProxy) {
        wantSys = true;
        settings.resumeSystemProxyEnabled = true;
      } else if (supportsTun) {
        wantTun = true;
        settings.resumeTunEnabled = true;
      }
    }
    settings.proxyEnabled = true;
    settings.tunEnabled = wantTun;
    settings.systemProxyEnabled = wantSys;
    await _persistSettings();
    notifyListeners();
    if (wantTun) {
      connecting = true;
      notifyListeners();
      try {
        await _restartLocalCore(elevated: true, fallbackOnElevationError: true);
      } catch (e) {
        _failStart(_errorText(e));
        _scheduleSupervisorRestart();
      }
      return;
    }
    if (wantSys) {
      if (!running) {
        // The daemon is still starting; _onConnected will apply system proxy.
        return;
      }
      try {
        await PlatformAdapter.setSystemProxy(
          enable: true,
          host: '127.0.0.1',
          port: mixedPort,
        );
        _scheduleExitCheck();
      } catch (e) {
        settings.systemProxyEnabled = false;
        settings.proxyEnabled = false;
        await _persistSettings();
        notifyListeners();
        showToast((e.toString().replaceFirst('Exception: ', '')).trim());
      }
    } else {
      _scheduleExitCheck();
    }
  }

  Future<void> _restartLocalCore({
    required bool elevated,
    bool fallbackOnElevationError = false,
  }) async {
    final oldController = _controllerAddr;
    final oldSecret = _secret;
    final oldElevated = _elevated;
    _stopSession();
    _api = null;
    running = false;
    connecting = true;
    _controllerAddr = '';
    _secret = '';
    _elevated = false;
    notifyListeners();
    if (oldController.isNotEmpty) {
      try {
        await PlatformAdapter.stopCore(
          controller: oldController,
          secret: oldSecret,
          elevated: oldElevated,
        );
      } catch (_) {}
    }
    try {
      await _launchLocal(elevated: elevated);
      _restartBackoff.reset();
      _supervisorTimer?.cancel();
      _supervisorTimer = null;
    } catch (e) {
      if (elevated && fallbackOnElevationError) {
        final firstError = _errorText(e);
        settings.tunEnabled = false;
        await _persistSettings();
        connecting = true;
        try {
          await _launchLocal(elevated: false);
          _restartBackoff.reset();
          showToast('$firstError，已以普通模式启动（未启用 TUN）');
          return;
        } catch (fallbackError) {
          rethrow;
        }
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Hosted web mode: same-origin reverse proxy managed by `clashx-core web`
  // ---------------------------------------------------------------------------

  Future<void> connectWeb() async {
    if (!isWeb) return;
    connecting = true;
    coreError = null;
    webNeedsLogin = false;
    notifyListeners();
    _stopSession();
    _api = null;
    running = false;
    final origin = Uri.base.origin;
    final api = MihomoApi(baseUrl: '$origin/api', secret: '');
    try {
      final version = await api.getVersion();
      _api = api;
      _secret = '';
      _controllerAddr = Uri.base.authority;
      _localMode = false;
      coreVersion = version;
      await _onConnected(isAndroidStart: false);
    } on ApiException catch (e) {
      running = false;
      connecting = false;
      _api = null;
      if (e.statusCode == 401) {
        webNeedsLogin = true;
        coreError = '需要登录：请打开启动日志中的登录链接';
      } else if (e.statusCode == 404) {
        coreError = '未找到 Clash-X Web 后端，请使用 clashx-core web 启动服务';
      } else {
        coreError = e.message;
      }
      _resetRuntimeState();
      notifyListeners();
    } catch (e) {
      running = false;
      connecting = false;
      _api = null;
      coreError = _errorText(e);
      _resetRuntimeState();
      notifyListeners();
    }
  }

  Future<void> reconnect() async {
    if (isWeb) {
      await connectWeb();
    } else if (isAndroid) {
      if (!running && !connecting) await _ensureAndroidCore();
    } else {
      if (!running && !connecting) await startLocal();
    }
  }

  // ---------------------------------------------------------------------------
  // Connected-state bootstrap
  // ---------------------------------------------------------------------------

  Future<void> _onConnected({required bool isAndroidStart}) async {
    final api = _api;
    if (api == null) {
      connecting = false;
      return;
    }
    running = true;
    connecting = false;
    coreError = null;
    startedAt = DateTime.now();
    _healthFails = 0;
    _addSystemLog(
      'Mihomo 内核已启动 (${coreVersion.isEmpty ? '未知版本' : coreVersion})',
    );
    _addSystemLog('已加载配置：${activeProfileOrNull?.name ?? '无配置文件'}');
    _startStreams();
    _startTimers();
    notifyListeners();
    await fetchConfigs(silent: true);
    await _refreshInfo();
    await fetchProxies(silent: true);
    if (isDesktopNative && proxyMasterOn && settings.systemProxyEnabled) {
      await _applySystemProxyAfterStart();
    }
    unawaited(fetchConnections(silent: true));
    unawaited(_autoCheckExitIp());
  }

  Future<void> fetchConfigs({bool silent = false}) async {
    final api = _api;
    if (api == null) return;
    try {
      final configs = await api.getConfigs();
      final modeValue = configs['mode']?.toString();
      if (modeValue != null &&
          const ['rule', 'global', 'direct'].contains(modeValue)) {
        settings.mode = modeValue;
      }
      final mp = configs['mixed-port'];
      if (mp is num && mp.toInt() > 0) mixedPort = mp.toInt();
      final tun = configs['tun'];
      if (tun is Map && !isAndroid) {
        final actual = tun['enable'] == true;
        if (actual != settings.tunEnabled) {
          settings.tunEnabled = actual;
        }
      }
      await _persistSettings();
      notifyListeners();
    } catch (e) {
      if (!silent) showToast(_errorText(e));
    }
  }

  Future<void> _refreshInfo() async {
    final api = _api;
    if (api == null) return;
    try {
      final info = await api.getCxInfo();
      if (info != null) {
        final lans =
            (info['lanIps'] as List?)?.whereType<String>().toList() ?? [];
        if (lans.isNotEmpty) lanIp = lans.first;
        final mp = info['mixedPort'];
        if (mp is num && mp.toInt() > 0) mixedPort = mp.toInt();
      } else if (!isWeb) {
        final ips = await PlatformAdapter.lanIPv4s();
        if (ips.isNotEmpty) lanIp = ips.first;
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Streams & timers
  // ---------------------------------------------------------------------------

  void _startStreams() {
    final api = _api;
    if (api == null || !running) return;
    _streams.start(
      trafficUri: api.wsUri('/traffic'),
      logsUri: api.wsUri('/logs', {'level': 'info'}),
      isActive: () => running,
      onTraffic: _handleTrafficMessage,
      onLog: _handleLogMessage,
    );
  }

  void _handleTrafficMessage(dynamic event) {
    try {
      final data = jsonDecode(event.toString());
      if (data is! Map) return;
      final newUp = (data['up'] as num?)?.toInt() ?? 0;
      final newDown = (data['down'] as num?)?.toInt() ?? 0;
      final newUpTotal = (data['upTotal'] as num?)?.toInt() ?? upTotal;
      final newDownTotal = (data['downTotal'] as num?)?.toInt() ?? downTotal;
      final newDownHistory = [...downHistory.skip(1), newDown];
      final newUpHistory = [...upHistory.skip(1), newUp];
      final changed =
          newUp != upSpeed ||
          newDown != downSpeed ||
          newUpTotal != upTotal ||
          newDownTotal != downTotal ||
          !listEquals(newDownHistory, downHistory) ||
          !listEquals(newUpHistory, upHistory);
      upSpeed = newUp;
      downSpeed = newDown;
      upTotal = newUpTotal;
      downTotal = newDownTotal;
      downHistory = newDownHistory;
      upHistory = newUpHistory;
      if (changed) notifyListeners();
    } catch (_) {}
  }

  void _handleLogMessage(dynamic event) {
    try {
      final data = jsonDecode(event.toString());
      if (data is! Map) return;
      final payload = data['payload']?.toString() ?? '';
      if (payload.isEmpty) return;
      final type = (data['type']?.toString() ?? 'info').toLowerCase();
      String level;
      if (type.contains('warn')) {
        level = 'WARN';
      } else if (type.contains('err')) {
        level = 'ERROR';
      } else if (payload.contains(' match ') ||
          (payload.contains('-->') && payload.contains(' using '))) {
        level = 'MATCH';
      } else {
        level = 'INFO';
      }
      if (_logStore.paused) return;
      _addLog(LogEntry(time: nowClock(), level: level, message: payload));
    } catch (_) {}
  }

  void _addLog(LogEntry entry) {
    _logStore.add(entry);
    _scheduleLogNotify();
  }

  void _addSystemLog(String message) {
    _logStore.addSystem(message);
  }

  void _scheduleLogNotify() {
    if (activeTab != 'logs' || _logNotifyTimer != null) return;
    _logNotifyTimer = Timer(const Duration(milliseconds: 80), () {
      _logNotifyTimer = null;
      if (!_disposed) notifyListeners();
    });
  }

  void _startTimers() {
    _stopTimers();
    _connTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (running) unawaited(fetchConnections(silent: true));
    });
    _proxyTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (running && (activeTab == 'proxies' || activeTab == 'control')) {
        unawaited(fetchProxies(silent: true));
      }
    });
    _healthTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (running) unawaited(_healthCheck());
    });
  }

  void _stopTimers() {
    _connTimer?.cancel();
    _proxyTimer?.cancel();
    _healthTimer?.cancel();
    _connTimer = null;
    _proxyTimer = null;
    _healthTimer = null;
    _perAppApplyTimer?.cancel();
  }

  void _stopStreams() {
    _streams.stop();
  }

  void _stopSession() {
    _exitMonitor.invalidate();
    _stopStreams();
    _stopTimers();
  }

  Future<void> _healthCheck() async {
    final api = _api;
    if (api == null) return;
    if (isAndroid) {
      final state = await AndroidVpnBridge.getState();
      if (state.fd > 0) _androidFd = state.fd;
      if (!state.running && !state.started) {
        await _handleLostConnection('VPN 已断开');
        return;
      }
      if (state.error != null && state.error!.isNotEmpty) {
        await _handleLostConnection(state.error!);
        return;
      }
    }
    try {
      await api.getVersion().timeout(const Duration(seconds: 3));
      _healthFails = 0;
    } catch (_) {
      _healthFails++;
      if (_healthFails >= 2) {
        await _handleLostConnection('与内核的连接已断开');
      }
    }
  }

  Future<void> _handleLostConnection(String message) async {
    if (!running && !connecting) return;
    final oldController = _controllerAddr;
    final oldSecret = _secret;
    final oldElevated = _elevated;
    _stopSession();
    _api = null;
    running = false;
    connecting = false;
    _controllerAddr = '';
    _secret = '';
    _elevated = false;
    if (isAndroid) {
      _resetRuntimeState();
      try {
        await AndroidVpnBridge.stopVpn();
      } catch (_) {}
      _androidSession = null;
      _androidFd = 0;
      settings.proxyEnabled = false;
      await _persistSettings();
      notifyListeners();
      showToast(message);
      return;
    }
    // Desktop: keep the last node snapshot visible while the supervisor
    // restarts the core daemon.
    _resetRuntimeState(keepProxies: true);
    notifyListeners();
    showToast(message);
    if (oldController.isNotEmpty) {
      try {
        await PlatformAdapter.stopCore(
          controller: oldController,
          secret: oldSecret,
          elevated: oldElevated,
        );
      } catch (_) {}
    }
    if (!_shuttingDown) _scheduleSupervisorRestart();
  }

  // ---------------------------------------------------------------------------
  // Runtime actions: mode, TUN, system proxy, exit IP
  // ---------------------------------------------------------------------------

  Future<void> setMode(String mode) async {
    if (!const ['rule', 'global', 'direct'].contains(mode)) return;
    final previousMode = settings.mode;
    final previousGroup = activeGroup;
    settings.mode = mode;
    _syncActiveGroupForMode();
    await _persistSettings();
    notifyListeners();
    final api = _api;
    if (!running || api == null) {
      return;
    }
    try {
      if (isAndroid) {
        // CMFA build disables PATCH /configs; use our route and refresh the
        // runtime YAML so later VPN/core restarts keep the selected mode.
        await api.cxSetMode(mode);
        await _writeAndroidRuntimeYaml();
      } else {
        await api.patchConfigs({'mode': mode});
      }
      _scheduleExitCheck(500);
    } catch (e) {
      settings.mode = previousMode;
      activeGroup = previousGroup;
      await _persistSettings();
      notifyListeners();
      showToast(_errorText(e));
    }
  }

  Future<void> setTun(bool value) async {
    if (isAndroid) return;
    if (isWeb) {
      final prev = settings.tunEnabled;
      settings.tunEnabled = value;
      await _persistSettings();
      notifyListeners();
      final api = _api;
      if (!running || api == null) {
        return;
      }
      try {
        await api.patchConfigs({
          'tun': {'enable': value},
        });
        await fetchConfigs(silent: true);
        final actual = settings.tunEnabled;
        if (actual != value) {
          showToast(value ? 'TUN 开启失败（后端可能缺少管理员权限）' : 'TUN 关闭失败');
        }
      } catch (e) {
        settings.tunEnabled = prev;
        await _persistSettings();
        notifyListeners();
        showToast('切换 TUN 失败：${_errorText(e)}');
      }
      return;
    }
    if (_masterSwitching) return;
    if (value) {
      if (settings.proxyEnabled && settings.tunEnabled) return;
      _masterSwitching = true;
      try {
        settings.proxyEnabled = true;
        settings.tunEnabled = true;
        settings.resumeTunEnabled = true;
        await _persistSettings();
        notifyListeners();
        connecting = true;
        notifyListeners();
        try {
          await _restartLocalCore(
            elevated: true,
            fallbackOnElevationError: true,
          );
        } catch (e) {
          _failStart(_errorText(e));
          _scheduleSupervisorRestart();
        }
        _scheduleExitCheck();
      } finally {
        _masterSwitching = false;
        notifyListeners();
      }
      return;
    }
    final wasActive = settings.tunEnabled;
    settings.tunEnabled = false;
    settings.resumeTunEnabled = false;
    if (!settings.systemProxyEnabled) settings.proxyEnabled = false;
    await _persistSettings();
    notifyListeners();
    if (!wasActive) {
      return;
    }
    _masterSwitching = true;
    connecting = true;
    notifyListeners();
    try {
      await _restartLocalCore(elevated: false);
      _scheduleExitCheck();
    } catch (e) {
      _failStart(_errorText(e));
      _scheduleSupervisorRestart();
    } finally {
      _masterSwitching = false;
      notifyListeners();
    }
  }

  Future<void> setSystemProxy(bool value) async {
    if (!supportsSystemProxy) {
      showToast('当前环境不支持设置系统代理');
      return;
    }
    if (value) {
      if (settings.proxyEnabled && settings.systemProxyEnabled) return;
      if (!running) {
        showToast('内核正在启动，请稍后再开启系统代理');
        return;
      }
      try {
        await PlatformAdapter.setSystemProxy(
          enable: true,
          host: '127.0.0.1',
          port: mixedPort,
        );
        settings.proxyEnabled = true;
        settings.systemProxyEnabled = true;
        settings.resumeSystemProxyEnabled = true;
        await _persistSettings();
        notifyListeners();
        _scheduleExitCheck();
      } catch (e) {
        settings.systemProxyEnabled = false;
        await _persistSettings();
        notifyListeners();
        showToast(_errorText(e));
      }
      return;
    }
    try {
      await PlatformAdapter.setSystemProxy(
        enable: false,
        host: '127.0.0.1',
        port: mixedPort,
      );
    } catch (_) {}
    settings.systemProxyEnabled = false;
    settings.resumeSystemProxyEnabled = false;
    if (!settings.tunEnabled) settings.proxyEnabled = false;
    await _persistSettings();
    notifyListeners();
    _scheduleExitCheck();
  }

  Future<void> _applySystemProxyAfterStart() async {
    try {
      await PlatformAdapter.setSystemProxy(
        enable: true,
        host: '127.0.0.1',
        port: mixedPort,
      );
    } catch (e) {
      settings.systemProxyEnabled = false;
      if (!settings.tunEnabled) settings.proxyEnabled = false;
      await _persistSettings();
      notifyListeners();
      showToast('系统代理开启失败：${_errorText(e)}');
    }
  }

  Future<void> _autoCheckExitIp() => _exitMonitor.autoCheck();

  void _scheduleExitCheck([int delayMs = 450]) => _exitMonitor.schedule(delayMs);

  Future<void> checkExitIp({bool silent = false}) =>
      _exitMonitor.check(silent: silent);

  // ---------------------------------------------------------------------------
  // Proxies
  // ---------------------------------------------------------------------------

  Future<void> fetchProxies({bool silent = false}) =>
      _proxyStore.fetch(silent: silent);

  void _syncActiveGroupForMode() => _proxyStore.syncActiveGroupForMode();

  void selectGroup(String name) => _proxyStore.selectGroup(name);

  void setProxySearch(String value) => _proxyStore.setSearch(value);

  void toggleProxySort() => _proxyStore.toggleSort();

  Future<void> selectNode(String nodeName) => _proxyStore.selectNode(nodeName);

  Future<void> testLatency() => _proxyStore.testLatency();

  // ---------------------------------------------------------------------------
  // Connections
  // ---------------------------------------------------------------------------

  Future<void> fetchConnections({bool silent = false}) =>
      _connectionFeed.fetch(silent: silent);

  Future<void> closeConnection(ConnectionItem item) =>
      _connectionFeed.close(item);

  Future<void> clearConnections() => _connectionFeed.clear();

  void setConnFilter(String filter) => _connectionFeed.setFilter(filter);

  void setConnSearch(String value) => _connectionFeed.setSearch(value);

  // ---------------------------------------------------------------------------
  // Logs
  // ---------------------------------------------------------------------------

  void setLogFilter(String filter) {
    _logStore.filter = filter;
    notifyListeners();
  }

  void toggleLogPause() {
    _logStore.paused = !_logStore.paused;
    notifyListeners();
  }

  void clearLogs() {
    _logNotifyTimer?.cancel();
    _logNotifyTimer = null;
    _logStore.clear();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Profiles
  // ---------------------------------------------------------------------------

  Future<void> selectProfile(String id) => _profiles.select(id);

  String _runtimeYamlForActive() {
    return buildRuntimeConfig(
      profile: activeProfileOrNull,
      settings: settings,
      isAndroid: isAndroid,
      androidFd: _androidFd,
    );
  }

  String _androidRuntimePath() => p.join(_dataDir, 'core', 'runtime.yaml');

  Future<void> _writeAndroidRuntimeYaml() async {
    if (!isAndroid) return;
    await PlatformAdapter.ensureDir(p.join(_dataDir, 'core'));
    await PlatformAdapter.writeText(
      _androidRuntimePath(),
      _runtimeYamlForActive(),
    );
  }

  /// Android uses the CMFA mihomo build, where PUT/PATCH /configs is disabled.
  /// Apply a new runtime YAML by rewriting the file and restarting the native
  /// core (re-establishing the VPN TUN when it was active).
  Future<void> _reloadAndroidRuntime() async {
    final session = _androidSession;
    if (session == null) throw CoreException('内核尚未启动');
    final result = await session.applyRuntimeYaml(
      yaml: _runtimeYamlForActive(),
      perAppMode: settings.effectivePerAppMode,
      packages: settings.perAppSelected,
    );
    coreVersion = result.version;
    final state = result.state;
    _androidFd = state.vpnActive ? state.fd : 0;
  }

  Future<void> applyActiveProfile() async {
    final api = _api;
    if (!running || api == null) return;
    if (isAndroid) {
      await _reloadAndroidRuntime();
      await fetchConfigs(silent: true);
      await fetchProxies(silent: true);
      _scheduleExitCheck(400);
      return;
    }
    final yaml = _runtimeYamlForActive();
    await api.putConfigsPayload(yaml);
    await fetchConfigs(silent: true);
    await fetchProxies(silent: true);
    _scheduleExitCheck(400);
  }

  Future<void> saveProfile({
    required String profileId,
    String? rawYaml,
    String? overrideYaml,
  }) => _profiles.save(
    profileId: profileId,
    rawYaml: rawYaml,
    overrideYaml: overrideYaml,
  );

  Future<void> addUrlProfile({
    required String name,
    required String url,
  }) => _profiles.addUrl(name: name, url: url);

  Future<void> addLocalProfile({
    required String name,
    required String content,
  }) => _profiles.addLocal(name: name, content: content);

  Future<bool> updateProfile(String id) => _profiles.update(id);

  Future<void> updateAllProfiles() => _profiles.updateAll();

  Future<void> deleteProfile(String id) async {
    if (editingProfileId == id) {
      editingProfileId = null;
      editingOverride = false;
    }
    await _profiles.delete(id);
  }

  void openEditor(String profileId, {bool override = false}) {
    editingProfileId = profileId;
    editingOverride = override;
    activeTab = 'profiles';
    notifyListeners();
  }

  void closeEditor() {
    editingProfileId = null;
    editingOverride = false;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Per-app proxy (Android)
  // ---------------------------------------------------------------------------

  Future<void> loadInstalledApps({bool force = false}) async {
    if (!isAndroid) return;
    if (appsLoading || (appsLoaded && !force)) return;
    appsLoading = true;
    notifyListeners();
    try {
      installedApps = await AndroidVpnBridge.getInstalledApps();
      appsLoaded = true;
    } catch (_) {
      installedApps = [];
    } finally {
      appsLoading = false;
      notifyListeners();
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
      notifyListeners();
      _scheduleVpnApply();
      return;
    }
    settings.perAppProxy = true;
    settings.perAppMode = mode;
    if (previous != 'all' &&
        previous != mode &&
        settings.perAppSelected.isNotEmpty) {
      settings.perAppSelected = [];
      showToast('已切换为${mode == 'whitelist' ? '白名单' : '黑名单'}，已清空已选应用');
    }
    await _persistSettings();
    notifyListeners();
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
    notifyListeners();
    _scheduleVpnApply();
  }

  void _scheduleVpnApply() {
    if (!running || !isAndroid || !settings.proxyEnabled) return;
    _perAppApplyTimer?.cancel();
    _perAppApplyTimer = Timer(const Duration(milliseconds: 450), () {
      if (running && isAndroid && settings.proxyEnabled) {
        unawaited(_restartAndroidVpn());
      }
    });
  }

  Future<void> _restartAndroidVpn() async {
    if (!running || !isAndroid || !settings.proxyEnabled) return;
    if (_masterSwitching) return;
    _masterSwitching = true;
    try {
      final session = _androidSession;
      if (session == null) return;
      final result = await session.restartVpn(
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );
      if (result.version.isNotEmpty) coreVersion = result.version;
      final state = result.state;
      _androidFd = state.vpnActive ? state.fd : 0;
    } catch (_) {
    } finally {
      _masterSwitching = false;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // UI helpers
  // ---------------------------------------------------------------------------

  void setTab(String tab) {
    if (activeTab == tab) return;
    activeTab = tab;
    if (tab != 'profiles') {
      editingProfileId = null;
    }
    notifyListeners();
    if (tab == 'proxies' || tab == 'control') {
      unawaited(fetchProxies(silent: true));
    }
    if (tab == 'connections') unawaited(fetchConnections(silent: true));
    if (tab == 'perapp') unawaited(loadInstalledApps());
  }

  void toggleTheme() {
    settings.darkMode = !settings.darkMode;
    _persistSettings();
    notifyListeners();
  }

  Future<void> shutdown({bool fast = false}) async {
    _shuttingDown = true;
    _supervisorTimer?.cancel();
    _supervisorTimer = null;
    _exitMonitor.invalidate();
    PlatformAdapter.onCoreExit = null;
    _stopSession();
    final tasks = <Future<void>>[];
    if (isDesktopNative && settings.systemProxyEnabled) {
      final restoreTimeout = fast
          ? const Duration(milliseconds: 900)
          : (defaultTargetPlatform == TargetPlatform.macOS
                ? const Duration(seconds: 20)
                : const Duration(seconds: 4));
      tasks.add(
        PlatformAdapter.setSystemProxy(
          enable: false,
          host: '127.0.0.1',
          port: mixedPort,
          fast: fast,
        ).timeout(restoreTimeout).catchError((_) {}),
      );
    }
    if (isAndroid) {
      _androidSession = null;
      tasks.add(
        AndroidVpnBridge.stopVpn()
            .timeout(const Duration(seconds: 3))
            .catchError((_) {}),
      );
    }
    if (_controllerAddr.isNotEmpty && _localMode) {
      tasks.add(
        PlatformAdapter.stopCore(
          controller: _controllerAddr,
          secret: _secret,
          elevated: _elevated,
          fast: fast,
        )
            .timeout(
              fast
                  ? const Duration(milliseconds: 900)
                  : const Duration(seconds: 3),
            )
            .catchError((_) {}),
      );
    }
    if (tasks.isNotEmpty) {
      await Future.wait(tasks).timeout(
        fast ? const Duration(milliseconds: 1100) : const Duration(seconds: 24),
      );
    }
    PlatformAdapter.disposeAll();
  }

  @override
  void dispose() {
    _disposed = true;
    _logNotifyTimer?.cancel();
    _logNotifyTimer = null;
    _stopSession();
    _exitMonitor.dispose();
    toastNotifier.dispose();
    super.dispose();
  }
}
