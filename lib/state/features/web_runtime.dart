import 'dart:async';

import '../../models/models.dart';
import '../../models/profile_catalog.dart';
import '../../services/mihomo_api.dart';
import '../core/core_lifecycle.dart';
import 'profile_library.dart';

/// Shared runtime writes and profile edits participate in the same server CAS.
/// A stale response may trigger a resync, never a blind overwrite or rollback.
class WebRuntime {
  WebRuntime({
    required CoreLifecycle core,
    required ProfileLibrary profiles,
    required this.applyLive,
    required this.onCatalogChanged,
    required this.onError,
    required this.diagnostic,
  }) : _core = core,
       _profiles = profiles;

  final CoreLifecycle _core;
  final ProfileLibrary _profiles;
  final void Function(Map<String, dynamic>) applyLive;
  final Future<void> Function(bool profileChanged) onCatalogChanged;
  final void Function(String) onError;
  final void Function(String) diagnostic;
  int _epoch = 0;
  Object? _poll;
  bool _resyncRequested = false;
  bool _readFailed = false;

  // A hidden tab can outlive an HTTP read. Retire only the poll, not writes
  // already admitted under the current server revision.
  void pauseSync() {
    _poll = null;
    _resyncRequested = false;
  }

  void disconnect() {
    _epoch++;
    pauseSync();
    _readFailed = false;
    _profiles.disconnect(clear: !_core.reconnecting);
  }

  Future<void> sync({bool afterConflict = false}) async {
    if (_core.webPaused) return;
    if (_poll != null) {
      if (afterConflict) _resyncRequested = true;
      return;
    }
    final api = _core.api;
    final revision = _profiles.revision;
    if (api == null || revision == null || _core.busy || _core.needsLogin) {
      return;
    }
    final poll = _poll = Object();
    try {
      final catalog = await api.getProfiles(revision: revision);
      if (poll != _poll || _core.closed) return;
      if (catalog == null) {
        _readFailed = false;
        return;
      }
      final live = await api.getConfigs();
      if (poll != _poll || _core.closed || _core.busy) return;
      final previous = _profiles.activeProfileOrNull;
      final accepted = await _profiles.acceptRemote(
        catalog,
        revision,
        isCurrent: () => poll == _poll && !_core.busy,
      );
      if (!accepted) return;
      if (poll != _poll ||
          _core.closed ||
          _profiles.revision != catalog.revision) {
        return;
      }
      _readFailed = false;
      applyLive(live);
      final active = _profiles.activeProfileOrNull;
      await onCatalogChanged(
        previous?.id != active?.id || previous?.rawYaml != active?.rawYaml,
      );
    } on ApiException catch (error) {
      if (poll != _poll) return;
      if (error.statusCode == 401) {
        _core.authenticationExpired();
      } else if (!_readFailed) {
        _readFailed = true;
        diagnostic('服务器配置同步暂时不可用，将自动重试');
      }
    } finally {
      if (poll == _poll) {
        _poll = null;
        if (_resyncRequested) {
          _resyncRequested = false;
          unawaited(sync());
        }
      }
    }
  }

  Future<void> change(Map<String, dynamic> patch) async {
    final epoch = _epoch;
    try {
      await _core.editWebRuntime((api) async {
        final revision = _profiles.revision;
        if (revision == null || epoch != _epoch) throw CoreStopped('服务已断开');
        final next = await api.patchRuntime(patch, revision: revision);
        if (epoch != _epoch || _core.closed) return;
        final live = await api.getConfigs();
        if (epoch != _epoch || _core.closed) return;
        if (!_profiles.advanceRevision(revision, next)) {
          throw ApiException('服务器配置已更改', statusCode: 409);
        }
        applyLive(live);
      });
    } catch (error) {
      if (epoch != _epoch || _core.closed) return;
      if (error is ApiException && error.statusCode == 401) {
        _core.authenticationExpired();
        return;
      }
      if (error is ApiException && error.statusCode == 409) {
        await sync(afterConflict: true);
      }
      if (epoch == _epoch && !_core.needsLogin) onError(error.toString());
    }
  }

  Future<String> commit(ProfileChange change, String Function() payload) async {
    final epoch = _epoch;
    try {
      final revision = await _core.editWebRuntime((api) async {
        if (epoch != _epoch) throw CoreStopped('服务已断开');
        if (!change.apply) return api.putProfile(change, null);
        final live = await api.getConfigs();
        if (_core.closed || _core.needsLogin || epoch != _epoch) {
          throw CoreStopped('服务未连接，配置未保存');
        }
        applyLive(live);
        return api.putProfile(change, payload());
      });
      if (epoch != _epoch) throw CoreException('服务已重连，请确认当前配置');
      return revision;
    } on ApiException catch (error) {
      if (error.statusCode == 409 && epoch == _epoch) {
        unawaited(sync(afterConflict: true));
      }
      rethrow;
    }
  }
}
