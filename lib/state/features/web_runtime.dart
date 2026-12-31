import 'dart:async';

import '../../client/runtime_snapshot.dart';
import '../../models/models.dart';
import '../../models/profile_catalog.dart';
import '../../services/mihomo_api.dart';
import '../core/core_lifecycle.dart';
import 'profile_library.dart';

/// A pending read can be superseded by a version-checked user command.
/// After a failure only a matching catalog and snapshot may restore writes.
enum _Snapshot { pending, current, unavailable }

class _Read {
  _Read(this.catalog);
  final bool catalog;
  late final Future<void> done;
}

/// Owns the runtime half of the Web catalog. Every observation, including
/// network changes and command acknowledgements, passes through this owner.
class WebRuntime {
  WebRuntime({
    required CoreLifecycle core,
    required ProfileLibrary profiles,
    required this.applyLive,
    required this.onUnavailable,
    required this.onProfileChanged,
    required this.onError,
    required this.diagnostic,
  }) : _core = core,
       _profiles = profiles;

  final CoreLifecycle _core;
  final ProfileLibrary _profiles;
  final void Function(RuntimeSnapshot) applyLive;
  final void Function() onUnavailable;
  final Future<void> Function() onProfileChanged;
  final void Function(String) onError;
  final void Function(String) diagnostic;

  int _epoch = 0;
  _Read? _reading;
  _Snapshot _state = _Snapshot.pending;

  bool get snapshotUnavailable => _state == _Snapshot.unavailable;
  bool get snapshotCurrent => _state == _Snapshot.current;

  void _failed({bool report = false}) {
    if (snapshotUnavailable) return;
    _state = _Snapshot.unavailable;
    onUnavailable();
    if (report) diagnostic('服务器配置同步暂时不可用，将自动重试');
  }

  void _accept(RuntimeSnapshot snapshot) {
    _state = _Snapshot.current;
    applyLive(snapshot);
  }

  // Hiding retires only reads. A mutation already sent to the server must
  // still finish under its original revision, without being replayed on wake.
  void pauseSync() => _reading = null;

  void disconnect() {
    _epoch++;
    pauseSync();
    _state = _Snapshot.pending;
    _profiles.disconnect(clear: !_core.reconnecting);
  }

  Future<void> sync() => _read(catalog: true, silent: true);

  Future<void> selectionConflict() {
    // A poll already in progress can predate the rejected selection.
    pauseSync();
    _failed();
    return sync();
  }

  Future<void> refreshSnapshot({bool silent = false}) {
    if (!snapshotUnavailable) _state = _Snapshot.pending;
    return _read(catalog: false, silent: silent);
  }

  Future<void> _read({required bool catalog, required bool silent}) {
    final api = _core.api;
    final revision = _profiles.revision;
    if (api == null || revision == null || !_canRead) return Future.value();

    // Only a catalog poll can satisfy another read. Standalone snapshot
    // refreshes replace older standalone requests, and a catalog sync must
    // supersede a snapshot-only read instead of sharing its result.
    final active = _reading;
    if (active != null && active.catalog) return active.done;
    final read = _reading = _Read(catalog);
    return read.done = _observe(read, api, revision, silent);
  }

  bool get _canRead =>
      !_core.webPaused && !_core.busy && !_core.closed && !_core.needsLogin;

  Future<void> _observe(
    _Read read,
    MihomoApi api,
    String revision,
    bool silent,
  ) async {
    bool current() => read == _reading && _canRead && api == _core.api;
    try {
      final catalog = read.catalog
          ? await api.getProfiles(revision: revision)
          : null;
      if (!current() || revision != _profiles.revision) return;
      // A 204 confirms only the catalog. It cannot clear a failed snapshot.
      if (catalog == null && snapshotCurrent) return;
      final live = await api.control.snapshot(
        revision: catalog?.revision ?? revision,
      );
      if (!current() || revision != _profiles.revision) return;
      if (catalog == null) {
        _accept(live);
        return;
      }
      // The catalog installation may queue behind an edit. If this read
      // retires after installation the next poll still needs the live state.
      if (!snapshotUnavailable) _state = _Snapshot.pending;
      final previous = _profiles.activeProfileOrNull;
      final accepted = await _profiles.acceptRemote(
        catalog,
        revision,
        isCurrent: current,
      );
      if (!accepted || !current() || catalog.revision != _profiles.revision) {
        return;
      }
      // A selection conflict waits for the new nodes. Later snapshot
      // requests must not join a read that has already returned its data.
      _reading = null;
      _accept(live);
      final active = _profiles.activeProfileOrNull;
      if (previous?.id != active?.id ||
          previous?.runtimeContent != active?.runtimeContent) {
        await onProfileChanged();
      }
    } on ApiException catch (error) {
      if (!current() || revision != _profiles.revision) return;
      if (error.statusCode == 401) {
        _core.authenticationExpired();
      } else {
        _failed(report: silent);
        if (!silent) onError(error.toString());
      }
    } finally {
      if (read == _reading) _reading = null;
    }
  }

  bool _attached(int epoch) =>
      epoch == _epoch && !_core.closed && !_core.needsLogin;

  // Retire reads as soon as the write enters the lifecycle queue, even when
  // its reply is lost and the local revision therefore stays unchanged.
  Future<T> _edit<T>(
    int epoch,
    Future<T> Function(MihomoApi api) update, {
    bool fromProfileCommit = false,
  }) async {
    _Read? retired;
    try {
      return await _core.editWebRuntime((api) async {
        if (!_attached(epoch)) throw CoreStopped('服务已断开');
        if (snapshotUnavailable) throw CoreStopped('运行状态尚未同步，请稍后重试');
        retired = _reading;
        _reading = null;
        try {
          return await update(api);
        } on ApiException catch (error) {
          if (!_attached(epoch)) rethrow;
          final code = error.statusCode;
          if (code == 401) {
            _core.authenticationExpired();
          } else if (code == null ||
              code == 408 ||
              code == 409 ||
              code >= 500) {
            // Block the next queued write before releasing the lifecycle lock.
            _failed();
          }
          rethrow;
        }
      }, fromProfileCommit: fromProfileCommit);
    } on ApiException catch (error) {
      if (error.statusCode == 409 && _attached(epoch)) {
        // The outstanding poll may predate the conflict. Its response is
        // discarded, then a fresh conditional read reconciles the server.
        final pending = retired;
        if (pending == null) {
          // ProfileLibrary serializes commits and installation of a remote
          // result on the same queue. Release that queue before waiting.
          if (fromProfileCommit) {
            unawaited(sync());
          } else {
            await sync();
          }
        } else {
          unawaited(
            pending.done.then((_) {
              if (_attached(epoch) && snapshotUnavailable) return sync();
            }),
          );
        }
      }
      rethrow;
    }
  }

  Future<void> change(Map<String, dynamic> patch) async {
    final epoch = _epoch;
    try {
      await _edit(epoch, (api) async {
        final revision = _profiles.revision;
        if (revision == null) throw CoreStopped('服务已断开');
        final next = await api.patchRuntime(patch, revision: revision);
        if (!_attached(epoch)) return;
        final RuntimeSnapshot live;
        try {
          live = await api.control.snapshot(revision: next);
        } on ApiException {
          // The PATCH was acknowledged. A failed GET, even a 4xx, must not
          // leave the previous revision writable.
          if (_attached(epoch)) _failed();
          rethrow;
        }
        if (!_attached(epoch)) return;
        if (!_profiles.advanceRevision(revision, next)) {
          throw ApiException('服务器配置已更改', statusCode: 409);
        }
        _accept(live);
      });
    } catch (error) {
      if (_attached(epoch)) onError(error.toString());
    }
  }

  Future<bool> runtimeMatches({
    required String profileId,
    required String yaml,
  }) async {
    final epoch = _epoch;
    final api = _core.api;
    final revision = _profiles.revision;
    if (api == null || revision == null || !_attached(epoch) || !_canRead) {
      return false;
    }
    try {
      final same = await api.runtimeDiff(
        revision: revision,
        profileId: profileId,
        payload: yaml,
      );
      return same && _attached(epoch) && _profiles.revision == revision;
    } on ApiException catch (error) {
      if (error.statusCode == 401 && _attached(epoch)) {
        _core.authenticationExpired();
      }
      return false;
    }
  }

  Future<String> commit(ProfileChange change, String Function() payload) async {
    final epoch = _epoch;
    final revision = await _edit(epoch, (api) async {
      if (!change.apply) return api.putProfile(change, null);
      final live = await api.control.snapshot(revision: change.revision);
      if (!_attached(epoch)) throw CoreStopped('服务未连接，配置未保存');
      _accept(live);
      return api.putProfile(change, payload());
    }, fromProfileCommit: true);
    if (!_attached(epoch)) throw CoreException('服务已重连，请确认当前配置');
    return revision;
  }
}
