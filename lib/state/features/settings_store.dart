import 'dart:convert';

import '../../models/models.dart';
import '../../services/key_value_store.dart';
import '../../utils/serial_executor.dart';

class SettingsStore {
  SettingsStore(this._storage);

  static const _key = 'cx_settings_v1';
  final KeyValueStore _storage;
  AppSettings value = AppSettings();

  void load() {
    try {
      final raw = _storage.getString(_key);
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
    return _writes.run(() => _storage.setString(_key, snapshot));
  }
}
