import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../client/api_exception.dart';
import 'android_vpn.dart';
import 'native_profile_file_stage.dart';
import 'platform_adapter.dart';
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

  Future<void> replace(String next, PublishStagedProfile? publish) async {
    if (!_writing.add(_file.path)) throw StateError('配置库正在保存，请稍后重试');
    try {
      if (await _read(_file, _maxBytes) != current) {
        throw StateError('本地配置库已更改，请重新加载后重试');
      }
      if (publish == null) {
        await PlatformAdapter.writeText(_file.path, next);
      } else {
        await _stage(next, publish);
      }
      current = next;
    } finally {
      _writing.remove(_file.path);
    }
  }

  Future<void> _stage(String next, PublishStagedProfile publish) async {
    await _file.parent.create(recursive: true);
    final directory = await _file.parent.createTemp('.catalog-');
    var canRename = true;
    try {
      final candidate = File(p.join(directory.path, 'profiles-v2.json'));
      // The engine must never see a candidate before its private sibling
      // file has been written, flushed and closed under the writer lock.
      await PlatformAdapter.writeText(candidate.path, next);
      Future<void> rename() async {
        if (!canRename) throw StateError('配置事务已结束');
        canRename = false;
        await _rename(candidate, next);
      }

      try {
        await publish(
          Platform.isAndroid
              ? StagedProfile.service(candidate.path)
              : StagedProfile(candidate.path, rename),
        );
        if (canRename && await candidate.exists()) {
          throw StateError('配置事务未完成发布');
        }
      } on ApiException {
        // Desktop engine failures are not lost Android acknowledgements.
        rethrow;
      } on AndroidSessionSuperseded {
        rethrow;
      } on Exception {
        if (!canRename) rethrow; // The desktop rename was already reconciled.
        // A lost Binder reply can follow the service's commit rename.
        // Queue behind any in-flight publication before removing its file.
        if (Platform.isAndroid) await AndroidVpnBridge.syncCatalog();
        if (next == current ||
            await candidate.exists() ||
            await _read(_file, _maxBytes) != next) {
          rethrow;
        }
      }
    } finally {
      canRename = false;
      await removeStaging(directory);
    }
  }

  Future<void> _rename(File candidate, String next) async {
    try {
      await candidate.rename(_file.path);
    } on FileSystemException {
      // Compensation is safe only when the original bytes still own the
      // target. Do not overwrite a third version or an unreadable catalog.
      final String? observed;
      try {
        observed = await _read(_file, _maxBytes);
      } on Exception {
        throw ProfilePublicationUncertain();
      }
      if (next != current && observed == next) return;
      if (next != current && observed == current) rethrow;
      throw ProfilePublicationUncertain();
    }
  }
}
