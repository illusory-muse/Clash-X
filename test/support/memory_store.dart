import 'package:clashx/services/key_value_store.dart';

class MemoryStore implements KeyValueStore {
  final values = <String, String>{};
  String? rejectOnce;

  @override
  Future<void> load() async {}

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String value) async {
    if (key == rejectOnce) {
      rejectOnce = null;
      throw StateError('storage failed');
    }
    values[key] = value;
  }
}
