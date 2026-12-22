import 'package:shared_preferences/shared_preferences.dart';

import 'native_profile_file_stub.dart'
    if (dart.library.io) 'native_profile_file_io.dart';

/// A platform that outlives the UI publishes the staged file itself, in the
/// same operation as its runtime switch. Other writers publish by rename here.
typedef PublishStagedProfile = Future<void> Function(String path);
typedef ProfileCommit = Future<void> Function([PublishStagedProfile? publish]);

/// Settings and legacy keys use preferences; the native profile catalog needs
/// stronger guarantees than the preferences cache can provide.
class KeyValueStore {
  static const profileLibraryKey = 'cx_profile_library_v2';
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

  String? getString(String key) =>
      key == profileLibraryKey ? _profileFile.current : _prefs.getString(key);

  Future<void> replaceProfiles(
    String snapshot, [
    PublishStagedProfile? publish,
  ]) => _profileFile.replace(snapshot, publish);

  Future<void> setString(String key, String value) async {
    if (key == profileLibraryKey) throw StateError('配置库必须通过事务提交');
    final saved = await _prefs.setString(key, value);
    if (!saved) throw StateError('无法写入应用设置');
  }
}
