import 'native_profile_file_stage.dart';

// The Web library is always read and committed through the hosted catalog.
abstract class NativeProfileFile {
  static Future<NativeProfileFile?> open(int maxBytes) async => null;
  String? get current;
  Future<void> replace(String next, PublishStagedProfile? publish);
}
