import 'package:shared_preferences/shared_preferences.dart';

/// Thin persistence adapter for simple string key/value app data.
class KeyValueStore {
  SharedPreferences? _prefs;

  Future<void> load() async {
    _prefs ??= await SharedPreferences.getInstance();
  }

  String? getString(String key) => _prefs?.getString(key);

  Future<void> setString(String key, String value) async {
    await _prefs?.setString(key, value);
  }
}
