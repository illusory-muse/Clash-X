import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:path/path.dart' as p;

import '../models/models.dart' show CoreException;
import '../utils/serial_executor.dart';
import 'private_file_io.dart';

typedef ProxyValues = Map<String, Object?>;
typedef ProxyServices = Map<String, ProxyValues>;

/// A service is a macOS network service, the WinINet LAN connection, or the
/// GNOME desktop. A host, port and its enable flag belong to the same owner.
abstract class ProxyBackend {
  List<List<String>> get endpoints;
  List<String> get mode => const [];
  Future<ProxyServices> read(Set<String>? services);
  ProxyValues takeover(String service, ProxyValues original, int port);

  /// A partially edited endpoint may still send traffic to our listener.
  bool mayUseLoopback(ProxyValues live, List<String> endpoint, int port);

  /// Compare again before committing: writing the journal, or asking for
  /// administrator authorization, can take much longer than the initial read.
  Future<void> write(ProxyServices expected, ProxyServices next);
}

bool validProxyHost(Object? host) =>
    host is String && RegExp(r'^[a-zA-Z0-9._:\[\]%-]*$').hasMatch(host);

bool isLoopbackProxyHost(Object? host) =>
    host is String &&
    const {
      '127.0.0.1',
      'localhost',
      '::1',
      '[::1]',
    }.contains(host.trim().toLowerCase());

void checkProxyState(bool valid) {
  if (!valid) throw CoreException('无法安全还原此系统代理配置，未接管');
}

void checkProxyUnchanged(bool unchanged) {
  if (!unchanged) throw CoreException('系统代理已被其他程序或用户更改，未覆盖新设置');
}

abstract interface class ProxyStorage {
  Future<String?> load();
  Future<void> save(String? contents);
}

/// Stage in a private directory on the same volume and replace atomically.
/// The Windows backend additionally protects the contents with user DPAPI;
/// Unix backends never serialize authentication data or PAC URLs.
class FileProxyStorage implements ProxyStorage {
  FileProxyStorage(this.directory, {this.protect, this.unprotect});

  final Future<String> Function() directory;
  final Uint8List Function(Uint8List)? protect;
  final Uint8List Function(Uint8List)? unprotect;

  Future<File> _file() async => File(
    p.join(await directory(), 'system-proxy-${Platform.operatingSystem}.json'),
  );

  @override
  Future<String?> load() async {
    final file = await _file();
    try {
      checkProxyState(!await Link(file.path).exists());
      checkProxyState(await file.length() <= 1024 * 1024);
      final data = await file.readAsBytes();
      return utf8.decode(unprotect?.call(data) ?? data);
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> save(String? contents) async {
    final file = await _file();
    if (contents == null) {
      try {
        await file.delete();
      } on PathNotFoundException {
        // The in-memory lease may have outlived its backup file.
      }
      return;
    }
    final data = utf8.encode(contents);
    final bytes = protect?.call(data) ?? data;
    checkProxyState(bytes.length <= 1024 * 1024);
    await writePrivateFile(file, bytes);
  }
}

/// The original is never replaced by a second enable (including port changes).
/// `from` is non-null ONLY while a multi-setting write may be incomplete. Zero
/// means the original settings, otherwise it is the previous loopback port.
class _Lease {
  _Lease(this.original, this.port, {this.from});

  final ProxyServices original;
  final int port;
  final int? from;

  factory _Lease.decode(String contents) {
    try {
      final json = jsonDecode(contents) as Map;
      final port = json['port'] as int;
      final from = json['from'] as int?;
      checkProxyState(json['version'] == 1 && port > 0 && port <= 65535);
      checkProxyState(from == null || (from >= 0 && from <= 65535));
      return _Lease(
        {
          for (final entry in (json['original'] as Map).entries)
            entry.key as String: Map<String, Object?>.from(entry.value as Map),
        },
        port,
        from: from,
      );
    } catch (_) {
      // Do not surface parser exceptions containing the old proxy settings.
      throw CoreException('系统代理备份损坏，已保留原文件，请检查系统代理');
    }
  }

  String encode() => jsonEncode({
    'version': 1,
    'original': original,
    'port': port,
    'from': from,
  });
}

class ProxyOwnership {
  ProxyOwnership(this.backend, this.storage);

  final ProxyBackend backend;
  final ProxyStorage storage;
  final _operations = SerialExecutor();
  _Lease? _active;

  Future<void> _remember(_Lease lease) async {
    await storage.save(lease.encode());
    _active = lease;
  }

  // In particular a fast Windows exit cannot overtake an enable still saving
  // its journal. A timed-out native restore must also finish before its retry.
  Future<void> set({
    required bool enable,
    required String host,
    required int port,
    bool fast = false,
  }) => _operations.run(() async {
    final saved = _active == null ? await storage.load() : null;
    final lease = _active ?? (saved == null ? null : _Lease.decode(saved));
    if (!enable) {
      if (lease != null) await _restore(lease);
      return;
    }
    checkProxyState(host == '127.0.0.1' && port > 0 && port <= 65535);
    if (lease?.from != null) {
      // A crash in the middle of a change left no proof of a full takeover.
      // Clean it up rather than treating a half-written proxy as the baseline.
      await _restore(lease!);
      throw CoreException('上次系统代理切换未完成，已检查并清理，请重新开启');
    }
    final original = lease?.original ?? await backend.read(null);
    final next = _target(original, port);
    final current = lease == null ? original : _target(original, lease.port);
    if (lease != null) {
      checkProxyUnchanged(
        _matches(current, await backend.read(current.keys.toSet())),
      );
    }
    if (_matches(current, next)) return;
    await _remember(_Lease(original, port, from: lease?.port ?? 0));
    await _write(current, next);
    await _remember(_Lease(original, port));
  });

  ProxyServices _target(ProxyServices original, int port) {
    checkProxyState(original.isNotEmpty);
    return original.map((id, values) {
      final target = backend.takeover(id, values, port);
      checkProxyState(
        values.length == target.length && values.keys.every(target.containsKey),
      );
      return MapEntry(id, target);
    });
  }

  bool _matches(ProxyServices expected, ProxyServices actual) =>
      expected.keys.every((id) => mapEquals(expected[id], actual[id]));

  Future<void> _write(ProxyServices current, ProxyServices next) async {
    await backend.write(current, next);
    if (!_matches(next, await backend.read(next.keys.toSet()))) {
      throw CoreException('系统代理写入后未生效，请检查系统设置并重试');
    }
  }

  Future<void> _restore(_Lease lease) async {
    final original = lease.original;
    final owned = _target(original, lease.port);
    final previous = (lease.from ?? 0) > 0
        ? _target(original, lease.from!)
        : original;
    final live = await backend.read(original.keys.toSet());
    final ports = {lease.port, if ((lease.from ?? 0) > 0) lease.from!};
    final next = <String, ProxyValues>{};
    for (final id in original.keys) {
      final now = live[id];
      if (now == null) continue; // A removed macOS service is not recreated.
      final restore = {...now};
      final before = original[id]!;
      bool ours(String key) =>
          now[key] == owned[id]![key] ||
          (lease.from != null &&
              (now[key] == previous[id]![key] || now[key] == before[key]));
      var changedEndpoint = false;
      for (final group in backend.endpoints) {
        if (!group.every(ours)) {
          // Preserve both the external edits and the journal. Closing either
          // side of an interrupted port change could strand the OS proxy.
          for (final port in ports) {
            if (backend.mayUseLoopback(now, group, port)) {
              throw CoreException(
                '系统代理已被外部修改，仍可能使用本地端口 $port。请在系统网络设置中关闭或更改该代理后重试',
              );
            }
          }
          changedEndpoint = true;
          continue;
        }
        for (final key in group) {
          restore[key] = before[key];
        }
      }
      // Do not change the mode underneath a new, externally supplied server.
      if (!changedEndpoint) {
        for (final key in backend.mode.where(ours)) {
          restore[key] = before[key];
        }
      }
      if (!mapEquals(now, restore)) next[id] = restore;
    }
    if (next.isNotEmpty) {
      if (lease.from == null) {
        await _remember(_Lease(original, lease.port, from: 0));
      }
      await _write(live, next);
    }
    await storage.save(null);
    _active = null;
  }
}
