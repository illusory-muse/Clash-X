import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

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
    final file = result.files.single;
    if (file.bytes == null && (kIsWeb || file.path == null)) {
      throw const FormatException('无法读取所选配置文件');
    }
    final bytes = file.bytes ?? await file.xFile.readAsBytes();
    try {
      return PickedProfileFile(name: file.name, content: utf8.decode(bytes));
    } on FormatException {
      throw const FormatException('请选择 UTF-8 编码的配置文件');
    }
  }
}
