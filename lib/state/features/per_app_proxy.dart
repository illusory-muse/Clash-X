import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/android_vpn.dart';
import 'settings_store.dart';

/// Owns the Android picker and batches rapid taps into one native rule update.
class PerAppProxy extends ChangeNotifier {
  PerAppProxy({
    required SettingsStore settings,
    required this.persist,
    required this.canApply,
    required this.apply,
    required this.onToast,
  }) : _store = settings;

  final SettingsStore _store;
  final Future<void> Function() persist;
  final bool Function() canApply;
  final Future<void> Function() apply;
  final ValueChanged<String> onToast;
  AppSettings get _settings => _store.value;
  String get mode => _settings.effectivePerAppMode;
  Set<String> get selected => _settings.perAppSelected.toSet();

  List<InstalledApp>? _apps;
  bool _loading = false;
  bool get loading => _loading;
  bool get empty => _apps?.isEmpty ?? true;
  Timer? _timer;
  bool _disposed = false;

  String _search = '';
  String get search => _search;
  void setSearch(String value) {
    if (_disposed || mode == 'all' || _search == value) return;
    _search = value;
    notifyListeners();
  }

  List<InstalledApp> get matching {
    final apps = _apps ?? const <InstalledApp>[];
    final query = search.trim().toLowerCase();
    if (query.isEmpty) return apps;
    return apps
        .where(
          (app) =>
              app.name.toLowerCase().contains(query) ||
              app.packageName.toLowerCase().contains(query),
        )
        .toList();
  }

  Future<void> load() async {
    if (_disposed || mode == 'all' || _loading || _apps != null) return;
    _loading = true;
    notifyListeners();
    try {
      _apps = await AndroidVpnBridge.getInstalledApps().timeout(
        const Duration(seconds: 15),
      );
    } on Exception {
      if (!_disposed) onToast('无法读取应用列表，重新打开分应用代理可重试');
    } finally {
      _loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setMode(String next) async {
    if (_disposed ||
        next == mode ||
        !const ['all', 'whitelist', 'blacklist'].contains(next)) {
      return;
    }
    if (next == 'all') _search = '';
    _settings.perAppProxy = next != 'all';
    if (_settings.perAppProxy) {
      _settings.perAppMode = next;
      if (_settings.perAppSelected.isNotEmpty) {
        _settings.perAppSelected = [];
        onToast('已切换为${next == 'whitelist' ? '白名单' : '黑名单'}，已清空已选应用');
      }
      unawaited(load());
    }
    await _save();
  }

  Future<void> toggle(String packageName) async {
    if (_disposed) return;
    final packages = selected;
    if (!packages.add(packageName)) packages.remove(packageName);
    _settings.perAppSelected = packages.toList();
    await _save();
  }

  Future<void> _save() async {
    cancelPending();
    notifyListeners();
    await persist();
    if (_disposed || !canApply()) return;
    cancelPending();
    _timer = Timer(const Duration(milliseconds: 450), () {
      if (canApply()) unawaited(apply());
    });
  }

  void cancelPending() => _timer?.cancel();

  @override
  void dispose() {
    _disposed = true;
    cancelPending();
    super.dispose();
  }
}
