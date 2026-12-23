import 'package:clashx/services/key_value_store.dart';

class MemoryStore implements KeyValueStore {
  @override
  String? profileSnapshot;
  @override
  String? settingsSnapshot;

  @override
  Future<void> load() async {}

  @override
  Future<void> replaceProfiles(
    String snapshot, [
    PublishStagedProfile? publish,
  ]) async {
    await publish?.call(StagedProfile('test-catalog', () async {}));
    profileSnapshot = snapshot;
  }

  @override
  Future<void> saveSettings(String snapshot) async {
    settingsSnapshot = snapshot;
  }
}
