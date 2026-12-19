import 'package:file_picker/file_picker.dart';

import 'platform_adapter.dart';

class PickedProfileFile {
  const PickedProfileFile({required this.name, required this.content});

  final String name;
  final String content;
}

/// Infrastructure boundary for picking and reading local profile files.
class ProfileFilePicker {
  static Future<PickedProfileFile?> pick() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['yaml', 'yml', 'txt'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;
    final file = result.files.first;
    final content = await PlatformAdapter.readPickedFile(
      file.path,
      file.bytes,
    );
    return PickedProfileFile(name: file.name, content: content);
  }
}
