import 'package:shared_preferences/shared_preferences.dart';

import 'native_profile_file_stub.dart'
    if (dart.library.io) 'native_profile_file_io.dart';

/// A platform that outlives the UI publishes the staged file itself, in the
/// same operation as its runtime switch. Other writers publish by rename here.
typedef PublishStagedProfile = Future<void> Function(String path);
typedef ProfileCommit = Future<void> Function([PublishStagedProfile? publish]);

/// Only settings use preferences. Native profiles are committed as one file.
class KeyValueStore {
  static const _settingsKey = 'cx_settings_v1';
  static const maxLibraryBytes = 64 << 20;

  late SharedPreferences _prefs;
  NativeProfileFile? _profiles;
  int _loadGeneration = 0;

  Future<void> load() async {
    // A timed-out load may finish after a successful retry.
    final generation = ++_loadGeneration;
    _profiles = null;
    final prefs = await SharedPreferences.getInstance();
    final profiles = await NativeProfileFile.open(maxLibraryBytes);
    if (generation != _loadGeneration) return;
    _prefs = prefs;
    _profiles = profiles;
  }

  NativeProfileFile get _profileFile =>
      _profiles ?? (throw StateError('本地配置库尚未加载'));

  String? get profileSnapshot => _profileFile.current;
  String? get settingsSnapshot => _prefs.getString(_settingsKey);

  Future<void> replaceProfiles(
    String snapshot, [
    PublishStagedProfile? publish,
  ]) => _profileFile.replace(snapshot, publish);

  Future<void> saveSettings(String snapshot) async {
    final saved = await _prefs.setString(_settingsKey, snapshot);
    if (!saved) throw StateError('无法写入应用设置');
  }
}
