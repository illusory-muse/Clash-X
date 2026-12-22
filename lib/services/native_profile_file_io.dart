import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'platform_adapter.dart';
import 'android_vpn.dart';
import 'private_file_io.dart';

/// Unlike preferences (which may truncate on write and cache failed changes),
/// this snapshot is published by a single flushed, same-volume rename. It lives
/// outside the core's home, so provider caches cannot overwrite the library.
class NativeProfileFile {
  NativeProfileFile._(this._file, this._maxBytes, this.current);

  final File _file;
  final int _maxBytes;
  String? current;

  static Future<NativeProfileFile> open(int maxBytes) async {
    if (Platform.isAndroid) await AndroidVpnBridge.syncCatalog();
    final dir = await PlatformAdapter.appDataDir();
    final file = File(p.join(dir, 'profiles-v2.json'));
    return NativeProfileFile._(file, maxBytes, await _read(file, maxBytes));
  }

  static Future<String?> _read(File file, int maxBytes) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const FormatException('配置库路径不是普通文件');
    }
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const FormatException('配置库过大');
        }
        bytes.add(chunk);
      }
    } on PathNotFoundException {
      if (type == FileSystemEntityType.notFound) return null;
      rethrow;
    }
    return utf8.decode(bytes.takeBytes());
  }

  // Multiple controllers can overlap while the UI is being recreated. Compare
  // with disk under the writer lock, not just the caller's in-memory snapshot.
  static final _writing = <String>{};

  Future<void> replace(
    String next,
    Future<void> Function(String)? publish,
  ) async {
    if (!_writing.add(_file.path)) throw StateError('配置库正在保存，请稍后重试');
    try {
      if (await _read(_file, _maxBytes) != current) {
        throw StateError('本地配置库已更改，请重新加载后重试');
      }
      if (publish == null) {
        await PlatformAdapter.writeText(_file.path, next);
      } else {
        await _file.parent.create(recursive: true);
        final stage = await _file.parent.createTemp('.catalog-');
        try {
          final candidate = File(p.join(stage.path, 'profiles-v2.json'));
          await PlatformAdapter.writeText(candidate.path, next);
          await publish(candidate.path);
        } finally {
          // The service takes ownership by rename at publication.
          await removeStaging(stage);
        }
      }
      current = next;
    } finally {
      _writing.remove(_file.path);
    }
  }
}
