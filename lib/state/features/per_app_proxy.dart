import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/android_vpn.dart';
import '../../utils/format.dart';
import 'settings_store.dart';

/// The picker owns its draft across layout changes. Only Save publishes it.
class PerAppProxy extends ChangeNotifier {
  PerAppProxy({
    required SettingsStore settings,
    required this.needsApply,
    required this.apply,
    required this.onToast,
  }) : _store = settings;

  final SettingsStore _store;
  final bool Function() needsApply;
  final Future<bool> Function() apply;
  final ValueChanged<String> onToast;
  PerAppRules? _draft;
  PerAppRules get _rules => _draft ?? _store.value.perApp;
  String get mode => _rules.mode;
  Set<String> get selected => _rules.selected;
  bool get dirty => _draft != null || needsApply();
  bool _saving = false;
  bool get saving => _saving;

  List<InstalledApp>? _apps;
  bool _loading = false;
  bool get loading => _loading;
  bool get empty => _apps?.isEmpty ?? true;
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
    final packages = selected;
    if (query.isEmpty && packages.isEmpty) return apps;

    // Keep Android's order within each group, including search results.
    final checked = <InstalledApp>[];
    final unchecked = <InstalledApp>[];
    for (final app in apps) {
      if (query.isNotEmpty &&
          !app.name.toLowerCase().contains(query) &&
          !app.packageName.toLowerCase().contains(query)) {
        continue;
      }
      (packages.contains(app.packageName) ? checked : unchecked).add(app);
    }
    return checked..addAll(unchecked);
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

  void setMode(String next) {
    if (_disposed ||
        _saving ||
        next == mode ||
        !PerAppRules.modes.contains(next)) {
      return;
    }
    if (next == 'all') _search = '';
    _edit(
      PerAppRules(
        mode: next,
        whitelist: _rules.whitelist,
        blacklist: _rules.blacklist,
      ),
    );
    unawaited(load());
  }

  void toggle(String packageName) {
    if (_disposed || _saving || mode == 'all') return;
    final packages = selected.toSet();
    if (!packages.add(packageName)) packages.remove(packageName);
    _edit(
      PerAppRules(
        mode: mode,
        whitelist: mode == 'whitelist' ? packages : _rules.whitelist,
        blacklist: mode == 'blacklist' ? packages : _rules.blacklist,
      ),
    );
  }

  void _edit(PerAppRules next) {
    final saved = _store.value.perApp;
    final unchanged =
        next.mode == saved.mode &&
        setEquals(next.whitelist, saved.whitelist) &&
        setEquals(next.blacklist, saved.blacklist);
    _draft = unchanged ? null : next;
    notifyListeners();
  }

  void discard() {
    if (_disposed || (_draft == null && _search.isEmpty)) return;
    _draft = null;
    _search = '';
    notifyListeners();
  }

  Future<void> save() async {
    if (_disposed || _saving) return;
    if (!dirty) {
      onToast('当前设置已保存');
      return;
    }
    _saving = true;
    notifyListeners();
    try {
      if (_draft case final next?) {
        await _store.save(perApp: next);
        if (_disposed) return;
        _draft = null;
      }
      // The queue rechecks the VPN after a pending start or stop. On retry
      // only the native refresh is needed if the settings already persisted.
      final applied = await apply();
      if (_disposed) return;
      if (applied) {
        onToast('已保存分应用代理');
      } else if (needsApply()) {
        onToast('规则已保存，VPN 仍在使用旧规则，请再次点「保存」重试');
      }
    } catch (error) {
      if (!_disposed) onToast('保存分应用代理失败：${errorText(error)}');
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
