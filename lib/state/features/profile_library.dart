import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../domain/runtime_config.dart';
import '../../models/models.dart';
import '../../models/profile_catalog.dart';
import '../../services/key_value_store.dart';
import '../../services/subscription.dart';
import '../../utils/format.dart';
import '../core/operation_queue.dart';

typedef RemoteProfileCommit =
    Future<String> Function(ProfileChange change, Profile? active);

/// The core owns serialization and rollback. The commit callback stages the
/// catalog before a running engine may accept and publish the selection.
typedef ApplyActiveProfile =
    Future<void> Function(Profile? active, ProfileCommit commit);

/// Downloads may overlap. Changes to the library, the persisted selection and
/// the running core are committed in order, without replacing newer edits.
class ProfileLibrary {
  ProfileLibrary({
    required KeyValueStore storage,
    required ApplyActiveProfile applyActiveProfile,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    CoreOperationQueue? operations,
    this.commitRemote,
    this.onRemoteApplied,
    this.onUnauthorized,
    Future<String> Function(String)? fetch,
  }) : _changes = operations ?? CoreOperationQueue(),
       _storage = storage,
       _applyActiveProfile = applyActiveProfile,
       _onChanged = onChanged,
       _onToast = onToast,
       _fetch = fetch;

  static const _damaged = '本地配置库损坏或无法读取，已暂停写入。请备份并修复原始数据后重新加载';
  String? _loadError;
  String? get loadError => _loadError;
  String? _stored;
  bool _committing = false;
  bool _writesPaused = false;

  void pauseWrites() {
    if (_committing) throw CoreException('正在保存配置，请稍后再退出');
    _writesPaused = true;
    _session++;
    updatingProfiles.clear();
  }

  void resumeWrites() => _writesPaused = false;

  final RemoteProfileCommit? commitRemote;
  final VoidCallback? onRemoteApplied;
  final VoidCallback? onUnauthorized;
  bool get sharedCore => commitRemote != null;
  String? _revision;
  String? get revision => _revision;
  int _session = 0;
  final KeyValueStore _storage;
  final ApplyActiveProfile _applyActiveProfile;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final Future<String> Function(String)? _fetch;
  final CoreOperationQueue _changes;

  // Stop or a lost command can retire the runtime without changing the
  // library. Do not turn an edit from that runtime into an offline save.
  ({int catalog, int runtime}) get _generation =>
      (catalog: _session, runtime: _changes.epoch);

  List<Profile> profiles = const [];
  String activeProfileId = '';
  final Set<String> updatingProfiles = {};

  Profile? get activeProfileOrNull => find(activeProfileId);

  void load() {
    if (sharedCore) return;
    if (_committing) throw CoreException('正在保存配置，请稍后重试');
    _session++;
    updatingProfiles.clear();
    profiles = const [];
    activeProfileId = '';
    _loadError = _damaged;
    try {
      final snapshot = _storage.profileSnapshot;
      if (snapshot != null) {
        final document = jsonDecode(snapshot);
        if (document is! Map || document['version'] != 2) {
          throw const FormatException();
        }
        final result = Profile.recover(document['profiles']);
        profiles = List.unmodifiable(result.profiles);
        final id = document['activeProfileId'];
        if (id is! String || (id.isNotEmpty && find(id) == null)) {
          throw const FormatException();
        }
        activeProfileId = id;
        if (document.length != 3 || result.damaged) {
          throw const FormatException();
        }
      }
      _stored = snapshot;
      _loadError = null;
    } catch (_) {
      // Do not leak YAML, subscription credentials, or parser excerpts.
      throw CoreException(_damaged);
    }
  }

  void _checkWritable() {
    if (sharedCore) {
      if (_revision == null) throw CoreException('服务未连接，请在恢复后重试');
      return;
    }
    if (_writesPaused) throw CoreException('应用正在退出，配置未保存');
    if (_loadError case final message?) throw CoreException(message);
    try {
      // Never let an uninitialized or stale controller replace an existing library.
      if (_storage.profileSnapshot == _stored) return;
      _loadError = '本地配置库已更改，请重新加载后重试';
    } catch (_) {
      _loadError = _damaged;
    }
    throw CoreException(_loadError!);
  }

  void connect(ProfileCatalog catalog) {
    if (!sharedCore) throw StateError('本地配置库不支持远程目录');
    _session++;
    updatingProfiles.clear();
    _install(catalog);
  }

  void disconnect({required bool clear}) {
    if (!sharedCore) return;
    _session++;
    updatingProfiles.clear();
    _revision = null;
    if (clear) {
      profiles = [];
      activeProfileId = '';
    }
  }

  void _install(ProfileCatalog catalog) {
    _revision = catalog.revision;
    profiles = List.unmodifiable(catalog.profiles);
    activeProfileId = catalog.activeProfileId;
  }

  /// A revision-checked runtime PATCH changes no catalog entries. The caller
  /// checks the connection generation before acknowledging the response.
  bool advanceRevision(String expectedRevision, String nextRevision) {
    if (_revision != expectedRevision || nextRevision.isEmpty) return false;
    _revision = nextRevision;
    return true;
  }

  Future<bool> acceptRemote(
    ProfileCatalog catalog,
    String expectedRevision, {
    required bool Function() isCurrent,
  }) {
    final session = _generation;
    return _changes.run(() async {
      if (session != _generation ||
          _revision != expectedRevision ||
          !isCurrent()) {
        return false;
      }
      _install(catalog);
      _onChanged();
      return true;
    });
  }

  Profile? find(String id) => profiles.where((p) => p.id == id).firstOrNull;

  Future<void> _commit(
    List<Profile> next,
    String nextId, {
    bool reapply = false,
    Profile? changed,
    String? deleteId,
  }) async {
    final previous = activeProfileOrNull;
    final active = next.where((p) => p.id == nextId).firstOrNull;
    final needsApply =
        reapply ||
        sharedCore && activeProfileId != nextId ||
        previous?.runtimeContent != active?.runtimeContent;
    final remote = commitRemote;
    if (remote != null) {
      final session = _generation;
      final revision = _revision;
      if (revision == null) throw CoreException('服务器配置尚未加载');
      final change = ProfileChange(
        revision: revision,
        activeProfileId: nextId,
        profile: changed,
        deleteId: deleteId,
        apply: needsApply,
      );
      final runtimeChanged =
          activeProfileId != nextId ||
          previous?.runtimeContent != active?.runtimeContent;
      final saved = await remote(change, active);
      if (session != _generation || !advanceRevision(revision, saved)) {
        throw CoreException('服务或配置已更改，请确认当前配置');
      }
      profiles = List.unmodifiable(next);
      activeProfileId = nextId;
      if (needsApply && runtimeChanged) onRemoteApplied?.call();
      _onChanged();
      return;
    }

    _checkWritable();
    if (nextId.isNotEmpty && active == null) {
      throw CoreException('当前配置不存在');
    }
    final staged = List<Profile>.unmodifiable(next);
    final snapshot = jsonEncode({
      'version': 2,
      'activeProfileId': nextId,
      'profiles': staged,
    });
    if (exceedsUtf8Limit(snapshot, KeyValueStore.maxLibraryBytes)) {
      throw CoreException('本地配置库过大（最大 64 MB）');
    }

    var canCommit = true;
    var committed = false;
    Future<void> commit([PublishStagedProfile? publish]) async {
      if (!canCommit) throw StateError('配置事务已结束');
      canCommit = false;
      _checkWritable();
      try {
        await _storage.replaceProfiles(snapshot, publish);
      } on ProfilePublicationUncertain {
        _loadError = _damaged;
        rethrow;
      }
      _stored = snapshot;
      profiles = staged;
      activeProfileId = nextId;
      committed = true;
    }

    _committing = true;
    try {
      if (needsApply) {
        await _applyActiveProfile(active, commit);
        if (!committed) throw CoreException('配置尚未保存');
      } else {
        await commit();
      }
    } finally {
      canCommit = false;
      _committing = false;
      if (committed) _onChanged();
    }
  }

  Future<void> _enqueue(Future<void> Function() action, {bool report = false}) {
    final session = _generation;
    return _changes.run(() async {
      if (_generation != session) {
        if (report) throw CoreException('运行状态已变化，配置未保存，请重试');
        return;
      }
      await action();
    });
  }

  bool selectsOnTap(String id) =>
      find(id) != null && !(activeProfileId == id && !sharedCore);

  Future<void> select(String id) => _enqueue(() async {
    if (!selectsOnTap(id)) return;
    try {
      await _commit(profiles, id, reapply: sharedCore);
    } catch (e) {
      _onToast('切换配置失败：${errorText(e)}');
    }
  });

  Future<void> clearActive() => _enqueue(() async {
    if (activeProfileId.isEmpty) return;
    await _commit(profiles, '');
  });

  Future<void> save({
    required String profileId,
    String? name,
    String? url,
    String? rawYaml,
    String? expectedRawYaml,
    Profile? expectedMetadata,
  }) => _enqueue(() async {
    if (sharedCore) _checkWritable();
    final old = find(profileId);
    if (old == null) throw CoreException('配置不存在');
    if (expectedRawYaml != null && old.rawYaml != expectedRawYaml) {
      throw CoreException('原始配置已更新，请重新打开编辑器后再保存');
    }
    if (expectedMetadata != null &&
        (name != null && old.name != expectedMetadata.name ||
            url != null && old.url != expectedMetadata.url)) {
      throw CoreException('配置信息已更新，请重新打开后再保存');
    }
    final nextName = name?.trim() ?? old.name;
    if (name != null && nextName.isEmpty) {
      throw const FormatException('请输入配置名称');
    }
    if (url != null && !old.isSubscription) {
      throw const FormatException('本地配置不支持订阅地址');
    }
    final nextUrl = url == null
        ? old.url
        : SubscriptionFetcher.validateUrl(url);
    if (rawYaml != null && rawYaml != old.rawYaml) {
      final error = validateProfileYaml(
        rawYaml,
        subscription: old.isSubscription,
      );
      if (error != null) throw FormatException(error);
    }
    final reapply =
        sharedCore && profileId == activeProfileId && rawYaml != null;
    final yamlUnchanged = rawYaml == null || rawYaml == old.rawYaml;
    if (nextName == old.name && nextUrl == old.url && yamlUnchanged) {
      if (reapply) await _commit(profiles, activeProfileId, reapply: true);
      return;
    }
    await _replace(
      old,
      reapply: reapply,
      name: nextName,
      url: nextUrl,
      rawYaml: rawYaml,
    );
  }, report: true);

  Future<void> _replace(
    Profile old, {
    required bool reapply,
    String? name,
    String? url,
    String? rawYaml,
  }) {
    final updated = Profile(
      id: old.id,
      name: name ?? old.name,
      url: url ?? old.url,
      rawYaml: rawYaml ?? old.rawYaml,
      updatedAt: DateTime.now(),
    );
    return _commit(
      [for (final profile in profiles) profile == old ? updated : profile],
      activeProfileId,
      reapply: reapply,
      changed: updated,
    );
  }

  Future<String> _download(String url) async {
    _checkWritable();
    final session = _generation;
    final trimmed = SubscriptionFetcher.validateUrl(url);
    try {
      if (_fetch case final fetch?) {
        return SubscriptionFetcher.validateBody(await fetch(trimmed));
      }
      return await (sharedCore
          ? SubscriptionFetcher.fetchFromServer(trimmed)
          : SubscriptionFetcher.fetch(trimmed));
    } on SubscriptionFetchException catch (error) {
      if (sharedCore && session == _generation && error.statusCode == 401) {
        onUnauthorized?.call();
      }
      rethrow;
    }
  }

  Future<void> addUrl({required String name, required String url}) async {
    final session = _generation;
    final raw = await _download(url);
    if (session != _generation) throw CoreException('运行状态已变化，请重新添加订阅');
    final trimmed = url.trim();
    final host = Uri.parse(trimmed).host;
    final customName = name.trim();
    await _add(customName.isEmpty ? host : customName, raw, trimmed);
  }

  Future<void> addLocal({required String name, required String content}) async {
    final error = validateProfileYaml(content);
    if (error != null) throw FormatException(error);
    await _add(name.trim().isEmpty ? '本地配置' : name.trim(), content, '');
  }

  Future<void> _add(String name, String raw, String url) => _enqueue(() async {
    final now = DateTime.now();
    var serial = now.microsecondsSinceEpoch;
    while (find('p_$serial') != null) {
      serial++;
    }
    final profile = Profile(
      id: 'p_$serial',
      name: name,
      url: url,
      rawYaml: raw,
      updatedAt: now,
    );
    await _commit([profile, ...profiles], profile.id, changed: profile);
  }, report: true);

  Future<bool> update(String id) async {
    final profile = find(id);
    if (profile == null || updatingProfiles.contains(id)) return false;
    if (!profile.isSubscription) {
      _onToast('「${profile.name}」是本地配置，无法在线更新');
      return false;
    }
    final session = _generation;
    try {
      await saveSubscription(profile);
      return true;
    } catch (e) {
      if (session == _generation && find(id) != null) {
        _onToast('更新失败：${errorText(e)}');
      }
      return false;
    }
  }

  // Fetch outside the write queue. Commit the submitted details and the
  // downloaded YAML together, even when only the update time has changed.
  Future<void> saveSubscription(
    Profile source, {
    String? name,
    String? url,
  }) async {
    final id = source.id;
    final current = find(id);
    if (!source.isSubscription ||
        current == null ||
        current.url != source.url ||
        current.rawYaml != source.rawYaml ||
        name != null && current.name != source.name) {
      throw CoreException('配置已更改，请重新打开后再保存');
    }
    final nextName = name?.trim();
    if (nextName != null && nextName.isEmpty) {
      throw const FormatException('请输入配置名称');
    }
    if (!updatingProfiles.add(id)) throw CoreException('订阅正在更新，请稍后重试');
    final session = _session;
    _onChanged();
    try {
      if (!await _refresh(source, name: nextName, url: url)) {
        throw CoreException('运行状态或配置已变化，请重新打开后再保存');
      }
    } finally {
      if (session == _session) {
        updatingProfiles.remove(id);
        _onChanged();
      }
    }
  }

  Future<bool> _refresh(Profile source, {String? name, String? url}) async {
    final session = _generation;
    final address = url?.trim() ?? source.url;
    final raw = await _download(address);
    return _changes.run(() async {
      if (session != _generation) return false;
      final current = find(source.id);
      if (current == null) return false;
      if (current.url != source.url) {
        throw CoreException('下载期间已更改订阅地址，请重新更新');
      }
      if (current.rawYaml != source.rawYaml) {
        throw CoreException('下载期间已编辑原始配置，请重新更新');
      }
      if (name != null && current.name != source.name) {
        throw CoreException('下载期间已更改配置名称，请重新打开后再保存');
      }
      await _replace(
        current,
        name: name,
        url: address,
        rawYaml: raw,
        reapply: sharedCore && current.id == activeProfileId,
      );
      return true;
    });
  }

  Future<void> updateAll() async {
    final targets = profiles.where((p) => p.isSubscription).toList();
    if (targets.isEmpty) {
      _onToast('没有可在线更新的订阅');
      return;
    }
    targets.removeWhere((p) => updatingProfiles.contains(p.id));
    if (targets.isEmpty) return;
    final session = _generation;
    updatingProfiles.addAll(targets.map((p) => p.id));
    _onChanged();
    var success = 0;
    var failed = 0;
    String? firstError;
    for (final (index, target) in targets.indexed) {
      if (session.catalog != _session) return;
      if (session.runtime != _changes.epoch) {
        // Completed items may already belong to a new update. Release only
        // this batch's unstarted items, preserving any newer reservations.
        updatingProfiles.removeAll(targets.skip(index).map((p) => p.id));
        _onChanged();
        return;
      }
      try {
        if (await _refresh(target)) success++;
      } catch (e) {
        failed++;
        firstError ??= '「${target.name}」${errorText(e)}';
      } finally {
        if (session.catalog == _session) {
          updatingProfiles.remove(target.id);
          _onChanged();
        }
      }
    }
    if (firstError != null && session == _generation) {
      _onToast('已更新 $success 个订阅，$failed 个失败：$firstError');
    }
  }

  Future<void> delete(String id) => _enqueue(() async {
    if (find(id) == null) return;
    final next = profiles.where((p) => p.id != id).toList();
    final nextId = id == activeProfileId
        ? next.firstOrNull?.id ?? ''
        : activeProfileId;
    try {
      await _commit(next, nextId, deleteId: id);
    } catch (e) {
      _onToast('删除配置失败：${errorText(e)}');
    }
  });
}
