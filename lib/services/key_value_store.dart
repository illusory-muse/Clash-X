import 'package:shared_preferences/shared_preferences.dart';

/// Thin persistence adapter for simple string key/value app data.
class KeyValueStore {
  late SharedPreferences _prefs;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
  }

  String? getString(String key) => _prefs.getString(key);

  Future<void> setString(String key, String value) async {
    final saved = await _prefs.setString(key, value);
    if (!saved) throw StateError('无法写入应用设置');
  }
}
