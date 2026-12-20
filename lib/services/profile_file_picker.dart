import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

class PickedProfileFile {
  const PickedProfileFile({required this.name, required this.content});

  final String name;
  final String content;
}

/// Infrastructure boundary for picking and reading local profile files.
class ProfileFilePicker {
  static const int maxBytes = 2 * 1024 * 1024;

  static Future<PickedProfileFile?> pick() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['yaml', 'yml', 'txt'],
      withData: false,
      withReadStream: true,
    );
    if (result == null || result.files.isEmpty) return null;
    final file = result.files.single;
    if (file.size > maxBytes) {
      throw const FormatException('配置文件过大（最大 2 MB）');
    }
    final bytes = await _readBytes(file);
    if (bytes.length > maxBytes) {
      throw const FormatException('配置文件过大（最大 2 MB）');
    }
    try {
      return PickedProfileFile(name: file.name, content: utf8.decode(bytes));
    } on FormatException {
      throw const FormatException('请选择 UTF-8 编码的配置文件');
    }
  }

  static Future<Uint8List> _readBytes(PlatformFile file) async {
    final direct = file.bytes;
    if (direct != null) return direct;
    Stream<List<int>>? stream = file.readStream;
    if (stream == null) {
      final path = file.path;
      if (kIsWeb || path == null) {
        throw const FormatException('无法读取所选配置文件');
      }
      stream = file.xFile.openRead();
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in stream) {
      total += chunk.length;
      if (total > maxBytes) {
        throw const FormatException('配置文件过大（最大 2 MB）');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}
