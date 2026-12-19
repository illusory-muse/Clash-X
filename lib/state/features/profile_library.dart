import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/models.dart';
import '../../services/runtime_config.dart';
import '../../services/subscription.dart';

/// Owns the profile list, active selection, persistence, validation and
/// subscription refresh workflows. Core apply/reload is delegated to a callback
/// so this feature stays independent from the controller lifecycle.
class ProfileLibrary {
  ProfileLibrary({
    required SharedPreferences? Function() prefsProvider,
    required AppSettings Function() settingsProvider,
    required bool Function() runningProvider,
    required bool Function() isAndroidProvider,
    required int Function() androidFdProvider,
    required Future<void> Function() applyActiveProfile,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    required String Function(Object error) describeError,
    required VoidCallback onRefreshProxies,
  }) : _prefsProvider = prefsProvider,
       _settingsProvider = settingsProvider,
       _runningProvider = runningProvider,
       _isAndroidProvider = isAndroidProvider,
       _androidFdProvider = androidFdProvider,
       _applyActiveProfile = applyActiveProfile,
       _onChanged = onChanged,
       _onToast = onToast,
       _describeError = describeError,
       _onRefreshProxies = onRefreshProxies;

  static const String _profilesKey = 'cx_profiles_v1';
  static const String _activeProfileKey = 'cx_active_profile_v1';

  final SharedPreferences? Function() _prefsProvider;
  final AppSettings Function() _settingsProvider;
  final bool Function() _runningProvider;
  final bool Function() _isAndroidProvider;
  final int Function() _androidFdProvider;
  final Future<void> Function() _applyActiveProfile;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final String Function(Object error) _describeError;
  final VoidCallback _onRefreshProxies;

  List<Profile> profiles = [];
  String activeProfileId = '';
  final Set<String> updatingProfiles = {};

  Profile? get activeProfileOrNull {
    if (profiles.isEmpty) return null;
    return profiles.firstWhere(
      (e) => e.id == activeProfileId,
      orElse: () => profiles.first,
    );
  }

  void load() {
    final prefs = _prefsProvider();
    if (prefs == null) return;
    profiles = Profile.decodeList(prefs.getString(_profilesKey) ?? '');
    activeProfileId = prefs.getString(_activeProfileKey) ?? '';
    if (profiles.isEmpty) {
      activeProfileId = '';
    } else if (!profiles.any((e) => e.id == activeProfileId)) {
      activeProfileId = profiles.first.id;
    }
  }

  Future<void> persist() async {
    final prefs = _prefsProvider();
    if (prefs == null) return;
    await prefs.setString(_profilesKey, Profile.encodeList(profiles));
    await prefs.setString(_activeProfileKey, activeProfileId);
  }

  Profile? find(String id) {
    for (final profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  Future<void> select(String id) async {
    final profile = find(id);
    if (profile == null) return;
    if (activeProfileId == id) return;
    final previousId = activeProfileId;
    activeProfileId = id;
    await persist();
    _onChanged();
    if (_runningProvider()) {
      try {
        await _applyActiveProfile();
        _onToast('已切换配置：${profile.name}');
      } catch (e) {
        activeProfileId = previousId;
        await persist();
        _onChanged();
        try {
          await _applyActiveProfile();
        } catch (_) {}
        _onToast('切换配置失败：${_describeError(e)}');
      }
      _onRefreshProxies();
    } else {
      _onToast('已切换配置：${profile.name}');
    }
  }

  Future<void> save({
    required String profileId,
    String? rawYaml,
    String? overrideYaml,
  }) async {
    final idx = profiles.indexWhere((p) => p.id == profileId);
    if (idx < 0) throw CoreException('配置不存在');
    final old = profiles[idx];
    final newRaw = rawYaml ?? old.rawYaml;
    final yamlError = validateYamlFragment(newRaw);
    if (yamlError != null) {
      throw FormatException(yamlError);
    }
    if (overrideYaml != null) {
      final overrideError = validateYamlFragment(
        overrideYaml,
        allowEmpty: true,
      );
      if (overrideError != null) {
        throw FormatException('覆写配置：$overrideError');
      }
    }
    final updated = Profile(
      id: old.id,
      name: old.name,
      url: old.url,
      rawYaml: newRaw,
      overrideYaml: overrideYaml ?? old.overrideYaml,
      updatedAt: old.updatedAt,
    );
    profiles[idx] = updated;
    await persist();
    final isActive = activeProfileId == profileId;
    final running = _runningProvider();
    if (isActive && running) {
      try {
        await _applyActiveProfile();
      } catch (e) {
        profiles[idx] = old;
        await persist();
        try {
          await _applyActiveProfile();
        } catch (_) {}
        rethrow;
      }
    }
    if (isActive && !running) {
      try {
        buildRuntimeConfig(
          profile: updated,
          settings: _settingsProvider(),
          isAndroid: _isAndroidProvider(),
          androidFd: _androidFdProvider() > 0 ? _androidFdProvider() : 1,
        );
      } catch (e) {
        profiles[idx] = old;
        await persist();
        rethrow;
      }
    }
    _onChanged();
  }

  Future<void> addUrl({required String name, required String url}) async {
    final raw = await SubscriptionFetcher.fetch(url);
    final trimmedUrl = url.trim();
    var finalName = name.trim();
    if (finalName.isEmpty) {
      final host = Uri.tryParse(trimmedUrl)?.host ?? '';
      finalName = host.isNotEmpty ? host : '订阅配置';
    }
    final profile = Profile(
      id: 'p_${DateTime.now().millisecondsSinceEpoch}',
      name: finalName,
      url: trimmedUrl,
      rawYaml: raw,
      overrideYaml: Profile.defaultOverrideYaml,
      updatedAt: DateTime.now(),
    );
    await _addAndActivate(profile);
  }

  Future<void> addLocal({required String name, required String content}) async {
    final yamlError = validateYamlFragment(content);
    if (yamlError != null) throw FormatException(yamlError);
    var finalName = name.trim();
    if (finalName.isEmpty) finalName = '本地配置';
    final profile = Profile(
      id: 'p_${DateTime.now().millisecondsSinceEpoch}',
      name: finalName,
      url: '',
      rawYaml: content,
      overrideYaml: Profile.defaultOverrideYaml,
      updatedAt: DateTime.now(),
    );
    await _addAndActivate(profile);
  }

  Future<void> _addAndActivate(Profile profile) async {
    final oldProfiles = List<Profile>.from(profiles);
    final oldActive = activeProfileId;
    profiles = [profile, ...profiles];
    activeProfileId = profile.id;
    await persist();
    if (_runningProvider()) {
      try {
        await _applyActiveProfile();
      } catch (e) {
        profiles = oldProfiles;
        activeProfileId = oldActive;
        await persist();
        rethrow;
      }
    }
    _onChanged();
  }

  Future<bool> update(String id) async {
    final profile = find(id);
    if (profile == null) return false;
    if (profile.url.trim().isEmpty) {
      _onToast('「${profile.name}」是本地配置，无法在线更新');
      return false;
    }
    if (updatingProfiles.contains(id)) return false;
    updatingProfiles.add(id);
    _onChanged();
    try {
      final raw = await SubscriptionFetcher.fetch(profile.url);
      final idx = profiles.indexWhere((p) => p.id == id);
      if (idx < 0) return false;
      final current = profiles[idx];
      profiles[idx] = Profile(
        id: current.id,
        name: current.name,
        url: current.url,
        rawYaml: raw,
        overrideYaml: current.overrideYaml,
        updatedAt: DateTime.now(),
      );
      await persist();
      if (activeProfileId == id && _runningProvider()) {
        await _applyActiveProfile();
      }
      if (activeProfileId == id) _onRefreshProxies();
      _onChanged();
      _onToast('订阅 ${profile.name} 已更新');
      return true;
    } catch (e) {
      _onToast('更新失败：${_describeError(e)}');
      return false;
    } finally {
      updatingProfiles.remove(id);
      _onChanged();
    }
  }

  Future<void> updateAll() async {
    final targets = profiles.where((p) => p.url.trim().isNotEmpty).toList();
    if (targets.isEmpty) {
      _onToast('没有可在线更新的订阅');
      return;
    }
    for (final target in targets) {
      updatingProfiles.add(target.id);
    }
    _onChanged();
    var success = 0;
    var failed = 0;
    var activeChanged = false;
    for (final target in targets) {
      try {
        final raw = await SubscriptionFetcher.fetch(target.url);
        final idx = profiles.indexWhere((p) => p.id == target.id);
        if (idx >= 0) {
          final current = profiles[idx];
          profiles[idx] = Profile(
            id: current.id,
            name: current.name,
            url: current.url,
            rawYaml: raw,
            overrideYaml: current.overrideYaml,
            updatedAt: DateTime.now(),
          );
          if (current.id == activeProfileId) activeChanged = true;
          success++;
        }
      } catch (_) {
        failed++;
      }
      updatingProfiles.remove(target.id);
      _onChanged();
    }
    await persist();
    if (activeChanged && _runningProvider()) {
      try {
        await _applyActiveProfile();
      } catch (e) {
        _onToast('订阅已下载，但应用到内核失败：${_describeError(e)}');
        _onChanged();
        return;
      }
    }
    if (activeChanged) _onRefreshProxies();
    _onChanged();
    if (failed == 0) {
      _onToast('全部订阅已更新（$success 个）');
    } else {
      _onToast('已更新 $success 个订阅，$failed 个失败');
    }
  }

  Future<void> delete(String id) async {
    final wasActive = activeProfileId == id;
    profiles.removeWhere((p) => p.id == id);
    if (wasActive) {
      activeProfileId = profiles.isEmpty ? '' : profiles.first.id;
    }
    await persist();
    _onChanged();
    final deletedLast = profiles.isEmpty;
    if (wasActive && _runningProvider()) {
      try {
        await _applyActiveProfile();
      } catch (e) {
        _onToast('配置已删除，但热重载失败：${_describeError(e)}');
        return;
      }
    }
    _onToast(deletedLast ? '已删除最后一个配置（内核保持运行）' : '已删除配置');
  }
}
