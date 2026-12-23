import 'dart:convert';

import '../../models/models.dart';
import '../../services/key_value_store.dart';
import '../../utils/serial_executor.dart';

class SettingsStore {
  SettingsStore(this._storage);

  final KeyValueStore _storage;
  AppSettings value = AppSettings();

  void load() {
    try {
      final raw = _storage.settingsSnapshot;
      if (raw == null) return;
      value = AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on FormatException {
      throw CoreException('无法解析已保存的设置');
    } on TypeError {
      throw CoreException('已保存的设置格式不正确');
    }
  }

  final _writes = SerialExecutor();
  Future<void> get pending => _writes.pending;

  Future<void> save() {
    final snapshot = jsonEncode(value.toJson());
    // Only bound the caller's wait. The preferences writer keeps ownership
    // until the platform finishes, so a late write cannot overtake a newer one.
    return _writes
        .run(() => _storage.saveSettings(snapshot))
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw CoreException('等待系统保存设置超时，结果尚未确认'),
        );
  }
}
