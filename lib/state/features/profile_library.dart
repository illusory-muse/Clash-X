import 'package:flutter/foundation.dart';

import '../../domain/runtime_config.dart';
import '../../models/models.dart';
import '../../services/key_value_store.dart';
import '../../services/subscription.dart';
import '../../utils/format.dart';
import '../serial_executor.dart';

/// Downloads may overlap. Changes to the library, the persisted selection and
/// the running core are committed in order, using the latest local overrides.
class ProfileLibrary {
  ProfileLibrary({
    required KeyValueStore storage,
    required Future<void> Function() applyActiveProfile,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    this.sharedCore = false,
    Future<String> Function(String) fetch = SubscriptionFetcher.fetch,
  }) : _storage = storage,
       _applyActiveProfile = applyActiveProfile,
       _onChanged = onChanged,
       _onToast = onToast,
       _fetch = fetch;

  static const _profilesKey = 'cx_profiles_v1';
  static const _activeProfileKey = 'cx_active_profile_v1';

  // Browser storage is not a snapshot of the shared server's running config.
  final bool sharedCore;
  final KeyValueStore _storage;
  final Future<void> Function() _applyActiveProfile;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final Future<String> Function(String) _fetch;
  final _changes = SerialExecutor();

  List<Profile> profiles = [];
  String activeProfileId = '';
  final Set<String> updatingProfiles = {};

  Profile? get activeProfileOrNull =>
      profiles.isEmpty ? null : find(activeProfileId) ?? profiles.first;

  void load() {
    profiles = Profile.decodeList(_storage.getString(_profilesKey) ?? '');
    activeProfileId = _storage.getString(_activeProfileKey) ?? '';
    activeProfileId = activeProfileOrNull?.id ?? '';
  }

  Profile? find(String id) => profiles.where((p) => p.id == id).firstOrNull;

  Future<void> _commit(
    List<Profile> next,
    String nextId, {
    bool reapply = false,
  }) async {
    final previous = profiles;
    final previousId = activeProfileId;
    final previousActive = activeProfileOrNull;
    final listChanged = !identical(previous, next);
    final selectionChanged = previousId != nextId;

    Future<void> persist(List<Profile> list, String id) async {
      if (listChanged) {
        await _storage.setString(_profilesKey, Profile.encodeList(list));
      }
      if (selectionChanged) await _storage.setString(_activeProfileKey, id);
    }

    var applying = false;
    try {
      await persist(next, nextId);
      profiles = next;
      activeProfileId = nextId;
      final active = activeProfileOrNull;
      applying =
          reapply ||
          selectionChanged ||
          previousActive?.rawYaml != active?.rawYaml ||
          previousActive?.overrideYaml != active?.overrideYaml;
      if (applying) await _applyActiveProfile();
    } catch (error) {
      profiles = previous;
      activeProfileId = previousId;
      final failures = <String>[];
      try {
        await persist(previous, previousId);
      } catch (e) {
        failures.add('恢复已保存的配置失败：${errorText(e)}');
      }
      if (applying && !sharedCore) {
        try {
          await _applyActiveProfile();
        } catch (e) {
          failures.add('恢复内核配置失败：${errorText(e)}');
        }
      }
      if (failures.isNotEmpty) {
        throw CoreException([errorText(error), ...failures].join('；'));
      }
      rethrow;
    } finally {
      _onChanged();
    }
  }

  Future<void> select(String id) => _changes.run(() async {
    if (find(id) == null || activeProfileId == id && !sharedCore) return;
    try {
      await _commit(profiles, id, reapply: sharedCore);
    } catch (e) {
      _onToast('切换配置失败：${errorText(e)}');
    }
  });

  Future<void> save({
    required String profileId,
    String? name,
    String? url,
    String? rawYaml,
    String? overrideYaml,
    String? expectedRawYaml,
  }) => _changes.run(() async {
    final old = find(profileId);
    if (old == null) throw CoreException('配置不存在');
    if (expectedRawYaml != null && old.rawYaml != expectedRawYaml) {
      throw CoreException('原始配置已更新，请重新打开编辑器后再保存');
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
    if (rawYaml != null) {
      final error = validateYamlFragment(rawYaml);
      if (error != null) throw FormatException(error);
    }
    if (overrideYaml != null) {
      final error = validateYamlFragment(overrideYaml, allowEmpty: true);
      if (error != null) throw FormatException('覆写配置：$error');
    }
    final reapply =
        sharedCore &&
        profileId == activeProfileId &&
        (rawYaml != null || overrideYaml != null);
    final yamlUnchanged =
        (rawYaml == null || rawYaml == old.rawYaml) &&
        (overrideYaml == null || overrideYaml == old.overrideYaml);
    if (nextName == old.name && nextUrl == old.url && yamlUnchanged) {
      if (reapply) await _applyActiveProfile();
      return;
    }
    await _replace(
      old,
      reapply: reapply,
      name: nextName,
      url: nextUrl,
      rawYaml: rawYaml,
      overrideYaml: overrideYaml,
    );
  });

  Future<void> _replace(
    Profile old, {
    required bool reapply,
    String? name,
    String? url,
    String? rawYaml,
    String? overrideYaml,
  }) {
    final updated = Profile(
      id: old.id,
      name: name ?? old.name,
      url: url ?? old.url,
      rawYaml: rawYaml ?? old.rawYaml,
      overrideYaml: overrideYaml ?? old.overrideYaml,
      updatedAt: DateTime.now(),
    );
    return _commit(
      [for (final profile in profiles) profile == old ? updated : profile],
      activeProfileId,
      reapply: reapply,
    );
  }

  Future<void> addUrl({required String name, required String url}) async {
    final raw = await _fetch(url);
    final trimmed = url.trim();
    final host = Uri.tryParse(trimmed)?.host ?? '';
    final customName = name.trim();
    final fallback = host.isEmpty ? '订阅配置' : host;
    await _add(customName.isEmpty ? fallback : customName, raw, trimmed);
  }

  Future<void> addLocal({required String name, required String content}) async {
    final error = validateYamlFragment(content);
    if (error != null) throw FormatException(error);
    await _add(name.trim().isEmpty ? '本地配置' : name.trim(), content, '');
  }

  Future<void> _add(String name, String raw, String url) =>
      _changes.run(() async {
        final now = DateTime.now();
        final profile = Profile(
          id: 'p_${now.microsecondsSinceEpoch}',
          name: name,
          url: url,
          rawYaml: raw,
          updatedAt: now,
        );
        await _commit([profile, ...profiles], profile.id);
      });

  Future<bool> update(String id) async {
    final profile = find(id);
    if (profile == null || updatingProfiles.contains(id)) return false;
    if (!profile.isSubscription) {
      _onToast('「${profile.name}」是本地配置，无法在线更新');
      return false;
    }
    updatingProfiles.add(id);
    _onChanged();
    try {
      return await _refresh(profile);
    } catch (e) {
      _onToast('更新失败：${errorText(e)}');
      return false;
    } finally {
      updatingProfiles.remove(id);
      _onChanged();
    }
  }

  Future<bool> _refresh(Profile source) async {
    final raw = await _fetch(source.url);
    return _changes.run(() async {
      final current = find(source.id);
      if (current == null) return false;
      if (current.url != source.url) {
        throw CoreException('下载期间已更改订阅地址，请重新更新');
      }
      if (current.rawYaml != source.rawYaml) {
        throw CoreException('下载期间已编辑原始配置，请重新更新');
      }
      await _replace(
        current,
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
    updatingProfiles.addAll(targets.map((p) => p.id));
    _onChanged();
    var success = 0;
    var failed = 0;
    String? firstError;
    for (final target in targets) {
      try {
        if (await _refresh(target)) success++;
      } catch (e) {
        failed++;
        firstError ??= '「${target.name}」${errorText(e)}';
      } finally {
        updatingProfiles.remove(target.id);
        _onChanged();
      }
    }
    if (firstError != null) {
      _onToast('已更新 $success 个订阅，$failed 个失败：$firstError');
    }
  }

  Future<void> delete(String id) => _changes.run(() async {
    if (find(id) == null) return;
    final next = profiles.where((p) => p.id != id).toList();
    final nextId = id == activeProfileId
        ? next.firstOrNull?.id ?? ''
        : activeProfileId;
    try {
      await _commit(next, nextId);
    } catch (e) {
      _onToast('删除配置失败：${errorText(e)}');
    }
  });
}
