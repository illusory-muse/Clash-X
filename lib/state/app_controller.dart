import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:yaml/yaml.dart';

import '../models/models.dart';
import '../services/android_vpn.dart';
import '../services/mihomo_api.dart';
import '../services/platform_adapter.dart';
import '../services/proxy_parser.dart';
import '../services/runtime_config.dart';
import '../services/subscription.dart';
import '../utils/format.dart';

class ToastData {
  ToastData(this.message, this.id);
  final String message;
  final int id;
}

class AppController extends ChangeNotifier {
  static const _profilesKey = 'cx_profiles_v1';
  static const _activeProfileKey = 'cx_active_profile_v1';
  static const _settingsKey = 'cx_settings_v1';

  SharedPreferences? _prefs;
  late AppSettings settings;
  List<Profile> profiles = [];
  String activeProfileId = '';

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
  ExitIpInfo? exitIpInfo;
  bool checkingExitIp = false;
  String? exitIpError;

  // Traffic
  int upSpeed = 0;
  int downSpeed = 0;
  int upTotal = 0;
  int downTotal = 0;
  List<int> downHistory = List<int>.filled(20, 0);
  List<int> upHistory = List<int>.filled(20, 0);

  // Proxies
  Map<String, ProxyEntry> _proxiesRaw = {};
  List<ProxyGroup> proxyGroups = [];
  String activeGroup = '';
  String proxySearch = '';
  bool proxySortLatency = false;
  bool testingLatency = false;

  // Connections
  List<ConnectionItem> connections = [];
  String connFilter = 'all';
  String connSearch = '';
  bool _fetchingConnections = false;
  String _connectionsSignature = '';
  String _proxiesSignature = '';

  // Logs
  List<LogEntry> logs = [];
  String logFilter = 'all';
  bool logPaused = false;

  // Per-app proxy
  List<InstalledApp> installedApps = [];
  bool appsLoading = false;
  bool appsLoaded = false;

  // Subscription updates
  final Set<String> updatingProfiles = {};

  // Internal plumbing
  int _sessionId = 0;
  WebSocketChannel? _trafficChannel;
  WebSocketChannel? _logsChannel;
  StreamSubscription? _trafficSub;
  StreamSubscription? _logsSub;
  Timer? _trafficReconnect;
  Timer? _logsReconnect;
  Timer? _connTimer;
  Timer? _proxyTimer;
  Timer? _healthTimer;
  Timer? _perAppApplyTimer;
  Timer? _supervisorTimer;
  Timer? _exitCheckTimer;
  bool _exitCheckPending = false;
  int _restartAttempt = 0;
  bool _shuttingDown = false;
  bool _masterSwitching = false;
  int _healthFails = 0;
  bool _fetchingProxies = false;

  Profile? get activeProfileOrNull {
    if (profiles.isEmpty) return null;
    return profiles.firstWhere(
      (e) => e.id == activeProfileId,
      orElse: () => profiles.first,
    );
  }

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

  int get leafNodeCount => countLeafNodes(_proxiesRaw);

  int? get coreProcessPid => PlatformAdapter.corePid(_controllerAddr);

  /// The built-in GLOBAL group is only meaningful in global mode; there it
  /// leads the list so it is the default/first tab.
  List<ProxyGroup> get visibleProxyGroups {
    final showGlobal = settings.mode == 'global';
    return [
      if (showGlobal)
        for (final g in proxyGroups)
          if (g.name == 'GLOBAL') g,
      for (final g in proxyGroups)
        if (g.name != 'GLOBAL') g,
    ];
  }

  ProxyGroup? get currentGroup {
    final groups = visibleProxyGroups;
    if (groups.isEmpty) return null;
    return groups.firstWhere(
      (g) => g.name == activeGroup,
      orElse: () => groups.first,
    );
  }

  void showToast(String message) {
    _toastSeq++;
    toastNotifier.value = ToastData(message, _toastSeq);
  }

  // ---------------------------------------------------------------------------
  // Initialization & persistence
  // ---------------------------------------------------------------------------

  Future<void> initialize() async {
    _prefs = await SharedPreferences.getInstance();
    try {
      final rawSettings = _prefs!.getString(_settingsKey);
      settings = rawSettings == null
          ? AppSettings()
          : AppSettings.fromJson(
              Map<String, dynamic>.from(jsonDecode(rawSettings) as Map),
            );
    } catch (_) {
      settings = AppSettings();
    }
    profiles = Profile.decodeList(_prefs!.getString(_profilesKey) ?? '');
    activeProfileId = _prefs!.getString(_activeProfileKey) ?? '';
    if (profiles.isEmpty) {
      activeProfileId = '';
    } else if (!profiles.any((e) => e.id == activeProfileId)) {
      activeProfileId = profiles.first.id;
    }
    mixedPort = settings.mixedPort;
    await _persistProfiles();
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

  Future<void> _persistProfiles() async {
    final prefs = _prefs;
    if (prefs == null) return;
    await prefs.setString(_profilesKey, Profile.encodeList(profiles));
    await prefs.setString(_activeProfileKey, activeProfileId);
  }

  Future<void> _persistSettings() async {
    final prefs = _prefs;
    if (prefs == null) return;
    await prefs.setString(_settingsKey, jsonEncode(settings.toJson()));
  }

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
      _restartAttempt = 0;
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
          _restartAttempt = 0;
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
    final shift = _restartAttempt > 4 ? 4 : _restartAttempt;
    final delayMs = 800 * (1 << shift);
    _restartAttempt++;
    _supervisorTimer = Timer(Duration(milliseconds: delayMs), () {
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

      await AndroidVpnBridge.startCore(
        homeDir: home,
        configPath: runtimePath,
        controller: controller,
        secret: secret,
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );

      final api = MihomoApi(baseUrl: baseUrl, secret: secret);
      final version = await _waitAndroidCore(
        api,
        expectVpn: false,
        afterGeneration: beforeStart.generation,
      );
      final state = await AndroidVpnBridge.getState();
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

  Future<String> _waitAndroidCore(
    MihomoApi api, {
    required bool expectVpn,
    int? afterGeneration,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final deadline = DateTime.now().add(timeout);
    String? lastError;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final state = await AndroidVpnBridge.getState();
      if (state.error != null && state.error!.isNotEmpty) {
        lastError = state.error;
        break;
      }
      if (!state.running && !state.started) {
        lastError = '内核服务已停止';
        break;
      }
      if (!state.started) continue;
      if (afterGeneration != null && state.generation <= afterGeneration) {
        continue;
      }
      try {
        final version = await api.getVersion().timeout(
          const Duration(seconds: 2),
        );
        if (state.vpnActive == expectVpn) return version;
      } catch (e) {
        lastError = _errorText(e);
      }
    }
    throw CoreException(lastError ?? '内核启动超时');
  }

  Future<void> _switchAndroidVpn(bool enable) async {
    if (!isAndroid) return;
    if (_masterSwitching) return;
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
      await AndroidVpnBridge.setVpnEnabled(
        enable,
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );
      final api =
          _api ??
          MihomoApi(baseUrl: 'http://$_controllerAddr', secret: _secret);
      final version = await _waitAndroidCore(
        api,
        expectVpn: enable,
        afterGeneration: initialState.generation,
      );
      final state = await AndroidVpnBridge.getState();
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
      showToast(enable ? 'VPN 已连接' : 'VPN 已断开，内核继续运行');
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
      await AndroidVpnBridge.stopVpn();
    } catch (_) {}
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
    showToast('VPN 已断开');
  }

  Future<void> stopLocal({bool disableSystemProxy = true}) async {
    if (!running && !connecting && !_localMode) return;
    if (_stopping) return;
    _stopping = true;
    final wasRunning = running;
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
    if (wasRunning) showToast(isAndroid ? 'VPN 已断开' : '内核已停止');
  }

  void _resetRuntimeState({bool keepProxies = false}) {
    upSpeed = 0;
    downSpeed = 0;
    upTotal = 0;
    downTotal = 0;
    downHistory = List<int>.filled(20, 0);
    upHistory = List<int>.filled(20, 0);
    connections = [];
    _connectionsSignature = '';
    if (!keepProxies) {
      proxyGroups = [];
      _proxiesSignature = '';
      _proxiesRaw = {};
    }
    exitIpInfo = null;
    exitIpError = null;
    checkingExitIp = false;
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
        showToast('代理已关闭（内核继续运行）');
      } catch (e) {
        _failStart(_errorText(e));
        _scheduleSupervisorRestart();
      }
    } else {
      showToast('代理已关闭（内核继续运行）');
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
        showToast('代理已开启，内核就绪后生效');
        return;
      }
      try {
        await PlatformAdapter.setSystemProxy(
          enable: true,
          host: '127.0.0.1',
          port: mixedPort,
        );
        showToast('代理已开启');
        _scheduleExitCheck();
      } catch (e) {
        settings.systemProxyEnabled = false;
        settings.proxyEnabled = false;
        await _persistSettings();
        notifyListeners();
        showToast((e.toString().replaceFirst('Exception: ', '')).trim());
      }
    } else {
      showToast('代理已开启');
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
      _restartAttempt = 0;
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
          _restartAttempt = 0;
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
    _sessionId++;
    final session = _sessionId;
    _connectTraffic(session);
    _connectLogs(session);
  }

  void _connectTraffic(int session) {
    if (session != _sessionId || !running) return;
    final api = _api;
    if (api == null) return;
    try {
      final channel = WebSocketChannel.connect(api.wsUri('/traffic'));
      _trafficChannel = channel;
      _trafficSub = channel.stream.listen(
        (event) {
          if (session != _sessionId || !running) return;
          try {
            final data = jsonDecode(event.toString());
            if (data is! Map) return;
            final newUp = (data['up'] as num?)?.toInt() ?? 0;
            final newDown = (data['down'] as num?)?.toInt() ?? 0;
            final newUpTotal = (data['upTotal'] as num?)?.toInt() ?? upTotal;
            final newDownTotal =
                (data['downTotal'] as num?)?.toInt() ?? downTotal;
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
        },
        onDone: () {
          if (session == _sessionId && running) {
            _trafficReconnect?.cancel();
            _trafficReconnect = Timer(const Duration(milliseconds: 1500), () {
              _connectTraffic(session);
            });
          }
        },
        onError: (_) {
          if (session == _sessionId && running) {
            _trafficReconnect?.cancel();
            _trafficReconnect = Timer(const Duration(milliseconds: 1500), () {
              _connectTraffic(session);
            });
          }
        },
        cancelOnError: true,
      );
    } catch (_) {
      _trafficReconnect?.cancel();
      _trafficReconnect = Timer(const Duration(milliseconds: 1500), () {
        _connectTraffic(session);
      });
    }
  }

  void _connectLogs(int session) {
    if (session != _sessionId || !running) return;
    final api = _api;
    if (api == null) return;
    try {
      final channel = WebSocketChannel.connect(
        api.wsUri('/logs', {'level': 'info'}),
      );
      _logsChannel = channel;
      _logsSub = channel.stream.listen(
        (event) {
          if (session != _sessionId || !running) return;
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
            if (logPaused) return;
            _addLog(LogEntry(time: nowClock(), level: level, message: payload));
          } catch (_) {}
        },
        onDone: () {
          if (session == _sessionId && running) {
            _logsReconnect?.cancel();
            _logsReconnect = Timer(const Duration(milliseconds: 1500), () {
              _connectLogs(session);
            });
          }
        },
        onError: (_) {
          if (session == _sessionId && running) {
            _logsReconnect?.cancel();
            _logsReconnect = Timer(const Duration(milliseconds: 1500), () {
              _connectLogs(session);
            });
          }
        },
        cancelOnError: true,
      );
    } catch (_) {
      _logsReconnect?.cancel();
      _logsReconnect = Timer(const Duration(milliseconds: 1500), () {
        _connectLogs(session);
      });
    }
  }

  void _addLog(LogEntry entry) {
    logs.add(entry);
    if (logs.length > 800) {
      logs.removeRange(0, logs.length - 800);
    }
    notifyListeners();
  }

  void _addSystemLog(String message) {
    logs.add(LogEntry(time: nowClock(), level: 'INFO', message: message));
    if (logs.length > 800) logs.removeRange(0, logs.length - 800);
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
    _trafficReconnect?.cancel();
    _logsReconnect?.cancel();
    _trafficReconnect = null;
    _logsReconnect = null;
    _trafficSub?.cancel();
    _logsSub?.cancel();
    _trafficSub = null;
    _logsSub = null;
    _trafficChannel?.sink.close();
    _logsChannel?.sink.close();
    _trafficChannel = null;
    _logsChannel = null;
  }

  void _stopSession() {
    _sessionId++;
    _exitCheckTimer?.cancel();
    _exitCheckTimer = null;
    _exitCheckPending = false;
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
    final label = mode == 'rule'
        ? '规则模式'
        : mode == 'global'
        ? '全局模式'
        : '直连模式';
    final api = _api;
    if (!running || api == null) {
      showToast('已选择$label');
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
      showToast(label);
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
        showToast(value ? 'TUN 已开启' : 'TUN 已关闭');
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
        } else {
          showToast(value ? 'TUN 已开启' : 'TUN 已关闭');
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
      showToast('TUN 已关闭');
      return;
    }
    _masterSwitching = true;
    connecting = true;
    notifyListeners();
    try {
      await _restartLocalCore(elevated: false);
      showToast(settings.proxyEnabled ? 'TUN 已关闭，系统代理保持开启' : 'TUN 已关闭');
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
        showToast('系统代理已开启');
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
    showToast(settings.proxyEnabled ? '系统代理已关闭，TUN 保持开启' : '系统代理已关闭');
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

  Future<void> _autoCheckExitIp() async {
    if (checkingExitIp) {
      _exitCheckPending = true;
      return;
    }
    final api = _api;
    if (!running || api == null) return;
    final session = _sessionId;
    checkingExitIp = true;
    exitIpError = null;
    notifyListeners();
    Object? lastError;
    try {
      const delays = [0, 500, 800, 1200, 1600];
      for (final delay in delays) {
        if (session != _sessionId || !running) return;
        if (delay > 0) {
          await Future<void>.delayed(Duration(milliseconds: delay));
        }
        if (session != _sessionId || !running) return;
        final direct = _exitProbeDirect;
        try {
          final info = await api.checkExitIp(direct: direct);
          if (direct != _exitProbeDirect) {
            _exitCheckPending = true;
            return;
          }
          exitIpInfo = info;
          exitIpError = null;
          lastError = null;
          break;
        } catch (e) {
          lastError = e;
        }
      }
      if (session != _sessionId) return;
      if (lastError != null) {
        exitIpError = lastError is ExitIpException
            ? lastError.message
            : _errorText(lastError);
      }
    } finally {
      checkingExitIp = false;
      notifyListeners();
      if (_exitCheckPending && running && !_shuttingDown) {
        _exitCheckPending = false;
        _scheduleExitCheck(120);
      }
    }
  }

  void _scheduleExitCheck([int delayMs = 450]) {
    _exitCheckTimer?.cancel();
    _exitCheckTimer = Timer(Duration(milliseconds: delayMs), () {
      _exitCheckTimer = null;
      unawaited(checkExitIp(silent: true));
    });
  }

  Future<void> checkExitIp({bool silent = false}) async {
    if (checkingExitIp) {
      _exitCheckPending = true;
      return;
    }
    final api = _api;
    if (!running || api == null) {
      if (!silent) showToast('内核未运行');
      return;
    }
    checkingExitIp = true;
    exitIpError = null;
    notifyListeners();
    final direct = _exitProbeDirect;
    try {
      final info = await api.checkExitIp(direct: direct);
      if (direct != _exitProbeDirect) {
        _exitCheckPending = true;
        return;
      }
      exitIpInfo = info;
    } on ExitIpException catch (e) {
      if (direct != _exitProbeDirect) {
        _exitCheckPending = true;
        return;
      }
      exitIpError = e.message;
      if (!silent) showToast(e.message);
    } catch (e) {
      if (direct != _exitProbeDirect) {
        _exitCheckPending = true;
        return;
      }
      exitIpError = _errorText(e);
      if (!silent) showToast(exitIpError!);
    } finally {
      checkingExitIp = false;
      notifyListeners();
      if (_exitCheckPending && running && !_shuttingDown) {
        _exitCheckPending = false;
        _scheduleExitCheck(120);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Proxies
  // ---------------------------------------------------------------------------

  Future<void> fetchProxies({bool silent = false}) async {
    final api = _api;
    if (api == null || _fetchingProxies) return;
    _fetchingProxies = true;
    try {
      final results = await Future.wait([
        api.getProxies(),
        api.getProviderProxies(),
      ]);
      _applyProxies(
        Map<String, dynamic>.from(results[0]),
        Map<String, dynamic>.from(results[1]),
      );
      final signature = proxyGroups
          .map(
            (g) =>
                '${g.name}:${g.type}:${g.now}:${g.nodes.map((n) => '${n.name}/${n.type}/${n.providerName}/${n.delay}/${n.alive}').join(',')}',
          )
          .join('|');
      if (signature != _proxiesSignature) {
        _proxiesSignature = signature;
        notifyListeners();
      }
    } catch (e) {
      if (!silent) showToast(_errorText(e));
    } finally {
      _fetchingProxies = false;
    }
  }

  void _applyProxies(
    Map<String, dynamic> raw, [
    Map<String, dynamic> providers = const {},
  ]) {
    final parsed = parseProxies(raw, providers, _profileGroupOrder());
    _proxiesRaw = parsed.entries;
    proxyGroups = parsed.groups;
    final groups = visibleProxyGroups;
    if (groups.isEmpty) {
      activeGroup = '';
    } else if (!groups.any((g) => g.name == activeGroup)) {
      final hasGlobal = groups.any((g) => g.name == 'GLOBAL');
      activeGroup = settings.mode == 'global' && hasGlobal
          ? 'GLOBAL'
          : groups.first.name;
    }
  }

  void _syncActiveGroupForMode() {
    final groups = visibleProxyGroups;
    if (groups.isEmpty) {
      activeGroup = '';
      return;
    }
    if (settings.mode == 'global' && groups.any((g) => g.name == 'GLOBAL')) {
      activeGroup = 'GLOBAL';
      return;
    }
    if (!groups.any((g) => g.name == activeGroup)) {
      activeGroup = groups.first.name;
    }
  }

  List<String> _profileGroupOrder() {
    final active = activeProfileOrNull;
    if (active == null) return [];
    try {
      final doc = loadYaml(active.rawYaml);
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
    notifyListeners();
  }

  void setProxySearch(String value) {
    proxySearch = value;
    notifyListeners();
  }

  void toggleProxySort() {
    proxySortLatency = !proxySortLatency;
    notifyListeners();
  }

  Future<void> selectNode(String nodeName) async {
    final api = _api;
    final group = currentGroup;
    if (!running || api == null || group == null) {
      showToast('内核未运行');
      return;
    }
    if (!group.canSelect) {
      showToast('「${group.name}」是${group.displayType}分组，无法手动切换');
      return;
    }
    final previous = group.now;
    if (previous == nodeName) return;
    proxyGroups = proxyGroups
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
    notifyListeners();
    try {
      await api.selectProxy(group.name, nodeName);
      showToast('${group.name} → $nodeName');
    } catch (e) {
      proxyGroups = proxyGroups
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
      notifyListeners();
      showToast(_errorText(e));
    }
  }

  Future<void> testLatency() async {
    final api = _api;
    final group = currentGroup;
    if (!running || api == null) {
      showToast('请先启动内核');
      return;
    }
    if (testingLatency) return;
    if (group == null) {
      showToast('当前没有可测试的分组');
      return;
    }
    final targets = group.nodes.where(isLatencyTestable).toList();
    if (targets.isEmpty) {
      showToast('当前分组没有可测速的节点');
      return;
    }
    testingLatency = true;
    notifyListeners();
    final results = <String, int>{};
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final idx = cursor++;
        if (idx >= targets.length) break;
        final node = targets[idx];
        final delay = node.hasProvider
            ? await api.getProviderDelay(node.providerName, node.name)
            : await api.getDelay(node.name);
        results[node.name] = delay ?? 0;
      }
    }

    final workers = List.generate(min(6, targets.length), (_) => worker());
    try {
      await Future.wait(workers);
    } catch (_) {}
    final groupName = group.name;
    proxyGroups = proxyGroups.map((g) {
      if (g.name != groupName) return g;
      final nodes = g.nodes.map((n) {
        if (!results.containsKey(n.name)) return n;
        final d = results[n.name]!;
        final hist = [...n.history, d];
        return ProxyEntry(
          name: n.name,
          type: n.type,
          now: n.now,
          all: n.all,
          delay: d,
          alive: d > 0,
          history: hist,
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
    testingLatency = false;
    notifyListeners();
    showToast('$groupName 测速完成');
  }

  // ---------------------------------------------------------------------------
  // Connections
  // ---------------------------------------------------------------------------

  Future<void> fetchConnections({bool silent = false}) async {
    final api = _api;
    if (api == null || _fetchingConnections) return;
    _fetchingConnections = true;
    try {
      final data = await api.getConnections();
      final rawList = data['connections'];
      final items = <ConnectionItem>[];
      if (rawList is List) {
        for (final raw in rawList) {
          if (raw is! Map) continue;
          final m = Map<String, dynamic>.from(raw);
          final meta = m['metadata'] is Map
              ? Map<String, dynamic>.from(m['metadata'] as Map)
              : <String, dynamic>{};
          final chains =
              (m['chains'] as List?)?.map((e) => e.toString()).toList() ?? [];
          final chain = chains.isNotEmpty ? chains.first : 'DIRECT';
          final upperChain = chain.toUpperCase();
          final isProxy =
              chain.isNotEmpty &&
              upperChain != 'DIRECT' &&
              upperChain != 'REJECT' &&
              upperChain != 'REJECT-DROP' &&
              upperChain != 'PASS';
          var host = meta['host']?.toString() ?? '';
          if (host.isEmpty) host = meta['destinationIP']?.toString() ?? '未知目标';
          final portRaw = meta['destinationPort'];
          final port = portRaw is num
              ? portRaw.toInt()
              : int.tryParse('${portRaw ?? ''}') ?? 0;
          final destIp = meta['destinationIP']?.toString() ?? '';
          if (meta['host'] != null &&
              host == destIp &&
              destIp.contains(':') &&
              port > 0) {
            host = '[$host]:$port';
          } else if (port > 0) {
            host = '$host:$port';
          }
          final network = (meta['network']?.toString() ?? 'tcp').toUpperCase();
          var process = '';
          final processPath = meta['processPath']?.toString() ?? '';
          if (processPath.isNotEmpty) {
            process = processPath.replaceAll('\\', '/').split('/').last;
          }
          if (process.isEmpty) process = '未知进程';
          items.add(
            ConnectionItem(
              id: m['id']?.toString() ?? '',
              host: host,
              network: network,
              process: process,
              chain: chain,
              rule:
                  '${m['rule'] ?? ''}${m['rulePayload'] != null && '${m['rulePayload']}'.isNotEmpty ? '(${m['rulePayload']})' : ''}',
              download: (m['download'] as num?)?.toInt() ?? 0,
              upload: (m['upload'] as num?)?.toInt() ?? 0,
              start: DateTime.tryParse(m['start']?.toString() ?? ''),
              isProxy: isProxy,
            ),
          );
        }
      }
      final signature = items
          .map(
            (c) =>
                '${c.id}|${c.host}|${c.chain}|${c.process}|${c.download}|${c.upload}',
          )
          .join(';');
      if (signature != _connectionsSignature) {
        _connectionsSignature = signature;
        connections = items;
        notifyListeners();
      }
    } catch (e, st) {
      debugPrint('fetchConnections failed: $e\n$st');
      if (!silent) showToast(_errorText(e));
    } finally {
      _fetchingConnections = false;
    }
  }

  Future<void> closeConnection(ConnectionItem item) async {
    final api = _api;
    if (api == null) return;
    try {
      await api.closeConnection(item.id);
      connections = connections.where((c) => c.id != item.id).toList();
      _connectionsSignature = '';
      notifyListeners();
      showToast('已断开连接');
    } catch (e) {
      showToast(_errorText(e));
    }
  }

  Future<void> clearConnections() async {
    final api = _api;
    if (api == null) return;
    try {
      await api.clearConnections();
      connections = [];
      _connectionsSignature = '';
      notifyListeners();
      showToast('已清空全部连接');
    } catch (e) {
      showToast(_errorText(e));
    }
  }

  void setConnFilter(String filter) {
    connFilter = filter;
    notifyListeners();
  }

  void setConnSearch(String value) {
    connSearch = value;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Logs
  // ---------------------------------------------------------------------------

  void setLogFilter(String filter) {
    logFilter = filter;
    notifyListeners();
  }

  void toggleLogPause() {
    logPaused = !logPaused;
    notifyListeners();
    showToast(logPaused ? '日志输出已暂停' : '日志输出已恢复');
  }

  void clearLogs() {
    logs = [];
    notifyListeners();
    showToast('已清空日志');
  }

  // ---------------------------------------------------------------------------
  // Profiles
  // ---------------------------------------------------------------------------

  Future<void> selectProfile(String id) async {
    final profile = _findProfile(id);
    if (profile == null) return;
    if (activeProfileId == id) return;
    final previousId = activeProfileId;
    activeProfileId = id;
    await _persistProfiles();
    notifyListeners();
    if (running) {
      try {
        await applyActiveProfile();
        showToast('已切换配置：${profile.name}');
      } catch (e) {
        activeProfileId = previousId;
        await _persistProfiles();
        notifyListeners();
        try {
          await applyActiveProfile();
        } catch (_) {}
        showToast('切换配置失败：${_errorText(e)}');
      }
      unawaited(fetchProxies(silent: true));
    } else {
      showToast('已切换配置：${profile.name}');
    }
  }

  Profile? _findProfile(String id) {
    for (final profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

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

  Future<void> _waitAndroidRestart(
    MihomoApi api, {
    required bool expectVpn,
    required int afterGeneration,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    coreVersion = await _waitAndroidCore(
      api,
      expectVpn: expectVpn,
      afterGeneration: afterGeneration,
      timeout: timeout,
    );
    final state = await AndroidVpnBridge.getState();
    _androidFd = state.vpnActive ? state.fd : 0;
  }

  /// Android uses the CMFA mihomo build, where PUT/PATCH /configs is disabled.
  /// Apply a new runtime YAML by rewriting the file and restarting the native
  /// core (re-establishing the VPN TUN when it was active).
  Future<void> _reloadAndroidRuntime() async {
    final api = _api;
    if (api == null) throw CoreException('内核尚未启动');
    final runtimePath = _androidRuntimePath();
    final previous = await PlatformAdapter.readText(runtimePath);
    final yaml = _runtimeYamlForActive();
    await PlatformAdapter.writeText(runtimePath, yaml);
    final before = await AndroidVpnBridge.getState();
    final wasVpn = before.vpnActive;
    final mode = settings.effectivePerAppMode;
    final packages = settings.perAppSelected;
    final home = p.join(_dataDir, 'core');
    try {
      if (wasVpn) {
        await AndroidVpnBridge.setVpnEnabled(
          false,
          perAppMode: mode,
          packages: packages,
        );
        await _waitAndroidRestart(
          api,
          expectVpn: false,
          afterGeneration: before.generation,
        );
        final mid = await AndroidVpnBridge.getState();
        await AndroidVpnBridge.setVpnEnabled(
          true,
          perAppMode: mode,
          packages: packages,
        );
        await _waitAndroidRestart(
          api,
          expectVpn: true,
          afterGeneration: mid.generation,
        );
      } else {
        await AndroidVpnBridge.startCore(
          homeDir: home,
          configPath: runtimePath,
          controller: _controllerAddr,
          secret: _secret,
          perAppMode: mode,
          packages: packages,
        );
        await _waitAndroidRestart(
          api,
          expectVpn: false,
          afterGeneration: before.generation,
        );
      }
    } catch (e) {
      _androidFd = 0;
      if (previous != null && previous != yaml) {
        try {
          final beforeRestore = await AndroidVpnBridge.getState();
          await PlatformAdapter.writeText(runtimePath, previous);
          await AndroidVpnBridge.startCore(
            homeDir: home,
            configPath: runtimePath,
            controller: _controllerAddr,
            secret: _secret,
            perAppMode: mode,
            packages: packages,
          );
          await _waitAndroidRestart(
            api,
            expectVpn: false,
            afterGeneration: beforeRestore.generation,
            timeout: const Duration(seconds: 15),
          );
          if (wasVpn) {
            final rolledBack = await AndroidVpnBridge.getState();
            await AndroidVpnBridge.setVpnEnabled(
              true,
              perAppMode: mode,
              packages: packages,
            );
            await _waitAndroidRestart(
              api,
              expectVpn: true,
              afterGeneration: rolledBack.generation,
              timeout: const Duration(seconds: 20),
            );
          }
        } catch (_) {}
      }
      rethrow;
    }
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
  }) async {
    final idx = profiles.indexWhere((p) => p.id == profileId);
    if (idx < 0) throw CoreException('配置不存在');
    final old = profiles[idx];
    final newRaw = rawYaml ?? old.rawYaml;
    final yamlError = validateYamlFragment(newRaw);
    if (yamlError != null) {
      throw FormatException(yamlError);
    }
    if (overrideYaml != null) {
      final overrideError = validateYamlFragment(
        overrideYaml,
        allowEmpty: true,
      );
      if (overrideError != null) {
        throw FormatException('覆写配置：$overrideError');
      }
    }
    final updated = Profile(
      id: old.id,
      name: old.name,
      url: old.url,
      rawYaml: newRaw,
      overrideYaml: overrideYaml ?? old.overrideYaml,
      updatedAt: old.updatedAt,
    );
    profiles[idx] = updated;
    await _persistProfiles();
    final isActive = activeProfileId == profileId;
    if (isActive && running) {
      try {
        await applyActiveProfile();
      } catch (e) {
        profiles[idx] = old;
        await _persistProfiles();
        try {
          await applyActiveProfile();
        } catch (_) {}
        rethrow;
      }
    }
    // Validate that an override fragment can actually be merged even when stopped.
    if (isActive && !running) {
      try {
        buildRuntimeConfig(
          profile: updated,
          settings: settings,
          isAndroid: isAndroid,
          androidFd: _androidFd > 0 ? _androidFd : 1,
        );
      } catch (e) {
        profiles[idx] = old;
        await _persistProfiles();
        rethrow;
      }
    }
    notifyListeners();
  }

  Future<void> addUrlProfile({
    required String name,
    required String url,
  }) async {
    final raw = await SubscriptionFetcher.fetch(url);
    final trimmedUrl = url.trim();
    var finalName = name.trim();
    if (finalName.isEmpty) {
      final host = Uri.tryParse(trimmedUrl)?.host ?? '';
      finalName = host.isNotEmpty ? host : '订阅配置';
    }
    final profile = Profile(
      id: 'p_${DateTime.now().millisecondsSinceEpoch}',
      name: finalName,
      url: trimmedUrl,
      rawYaml: raw,
      overrideYaml: Profile.defaultOverrideYaml,
      updatedAt: DateTime.now(),
    );
    await _addProfileAndActivate(profile);
  }

  Future<void> addLocalProfile({
    required String name,
    required String content,
  }) async {
    final yamlError = validateYamlFragment(content);
    if (yamlError != null) throw FormatException(yamlError);
    var finalName = name.trim();
    if (finalName.isEmpty) finalName = '本地配置';
    final profile = Profile(
      id: 'p_${DateTime.now().millisecondsSinceEpoch}',
      name: finalName,
      url: '',
      rawYaml: content,
      overrideYaml: Profile.defaultOverrideYaml,
      updatedAt: DateTime.now(),
    );
    await _addProfileAndActivate(profile);
  }

  Future<void> _addProfileAndActivate(Profile profile) async {
    final oldProfiles = List<Profile>.from(profiles);
    final oldActive = activeProfileId;
    profiles = [profile, ...profiles];
    activeProfileId = profile.id;
    await _persistProfiles();
    if (running) {
      try {
        await applyActiveProfile();
      } catch (e) {
        profiles = oldProfiles;
        activeProfileId = oldActive;
        await _persistProfiles();
        rethrow;
      }
    }
    notifyListeners();
  }

  Future<bool> updateProfile(String id) async {
    final profile = _findProfile(id);
    if (profile == null) return false;
    if (profile.url.trim().isEmpty) {
      showToast('「${profile.name}」是本地配置，无法在线更新');
      return false;
    }
    if (updatingProfiles.contains(id)) return false;
    updatingProfiles.add(id);
    notifyListeners();
    try {
      final raw = await SubscriptionFetcher.fetch(profile.url);
      final idx = profiles.indexWhere((p) => p.id == id);
      if (idx < 0) return false;
      final current = profiles[idx];
      profiles[idx] = Profile(
        id: current.id,
        name: current.name,
        url: current.url,
        rawYaml: raw,
        overrideYaml: current.overrideYaml,
        updatedAt: DateTime.now(),
      );
      await _persistProfiles();
      if (activeProfileId == id && running) {
        await applyActiveProfile();
      }
      if (activeProfileId == id) unawaited(fetchProxies(silent: true));
      notifyListeners();
      showToast('订阅 ${profile.name} 已更新');
      return true;
    } catch (e) {
      showToast('更新失败：${_errorText(e)}');
      return false;
    } finally {
      updatingProfiles.remove(id);
      notifyListeners();
    }
  }

  Future<void> updateAllProfiles() async {
    final targets = profiles.where((p) => p.url.trim().isNotEmpty).toList();
    if (targets.isEmpty) {
      showToast('没有可在线更新的订阅');
      return;
    }
    for (final target in targets) {
      updatingProfiles.add(target.id);
    }
    notifyListeners();
    var success = 0;
    var failed = 0;
    var activeChanged = false;
    for (final target in targets) {
      try {
        final raw = await SubscriptionFetcher.fetch(target.url);
        final idx = profiles.indexWhere((p) => p.id == target.id);
        if (idx >= 0) {
          final current = profiles[idx];
          profiles[idx] = Profile(
            id: current.id,
            name: current.name,
            url: current.url,
            rawYaml: raw,
            overrideYaml: current.overrideYaml,
            updatedAt: DateTime.now(),
          );
          if (current.id == activeProfileId) activeChanged = true;
          success++;
        }
      } catch (_) {
        failed++;
      }
      updatingProfiles.remove(target.id);
      notifyListeners();
    }
    await _persistProfiles();
    if (activeChanged && running) {
      try {
        await applyActiveProfile();
      } catch (e) {
        showToast('订阅已下载，但应用到内核失败：${_errorText(e)}');
        notifyListeners();
        return;
      }
    }
    if (activeChanged) unawaited(fetchProxies(silent: true));
    notifyListeners();
    if (failed == 0) {
      showToast('全部订阅已更新（$success 个）');
    } else {
      showToast('已更新 $success 个订阅，$failed 个失败');
    }
  }

  Future<void> deleteProfile(String id) async {
    final wasActive = activeProfileId == id;
    profiles.removeWhere((p) => p.id == id);
    if (wasActive) {
      activeProfileId = profiles.isEmpty ? '' : profiles.first.id;
    }
    if (editingProfileId == id) {
      editingProfileId = null;
      editingOverride = false;
    }
    await _persistProfiles();
    notifyListeners();
    final deletedLast = profiles.isEmpty;
    if (wasActive && running) {
      try {
        await applyActiveProfile();
      } catch (e) {
        showToast('配置已删除，但热重载失败：${_errorText(e)}');
        return;
      }
    }
    showToast(deletedLast ? '已删除最后一个配置（内核保持运行）' : '已删除配置');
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
      final api = _api;
      if (api == null) return;
      final before = await AndroidVpnBridge.getState();
      await AndroidVpnBridge.setVpnEnabled(
        false,
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );
      await _waitAndroidRestart(
        api,
        expectVpn: false,
        afterGeneration: before.generation,
      );
      final mid = await AndroidVpnBridge.getState();
      await AndroidVpnBridge.setVpnEnabled(
        true,
        perAppMode: settings.effectivePerAppMode,
        packages: settings.perAppSelected,
      );
      await _waitAndroidRestart(
        api,
        expectVpn: true,
        afterGeneration: mid.generation,
      );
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

  Future<void> shutdown() async {
    _shuttingDown = true;
    _supervisorTimer?.cancel();
    _supervisorTimer = null;
    _exitCheckTimer?.cancel();
    _exitCheckTimer = null;
    _exitCheckPending = false;
    PlatformAdapter.onCoreExit = null;
    _stopSession();
    final tasks = <Future<void>>[];
    if (isDesktopNative && settings.systemProxyEnabled) {
      final restoreTimeout = defaultTargetPlatform == TargetPlatform.macOS
          ? const Duration(seconds: 20)
          : const Duration(seconds: 4);
      tasks.add(
        PlatformAdapter.setSystemProxy(
          enable: false,
          host: '127.0.0.1',
          port: mixedPort,
        ).timeout(restoreTimeout).catchError((_) {}),
      );
    }
    if (isAndroid) {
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
        ).timeout(const Duration(seconds: 3)).catchError((_) {}),
      );
    }
    if (tasks.isNotEmpty) {
      await Future.wait(tasks).timeout(const Duration(seconds: 24));
    }
    PlatformAdapter.disposeAll();
  }

  @override
  void dispose() {
    _stopSession();
    toastNotifier.dispose();
    super.dispose();
  }
}
