import 'dart:async';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';

/// A subscription update also force-refreshes the HTTP proxy/rule providers
/// the updated config defines, instead of waiting for each provider's own
/// interval. Only the running config's providers can refresh, so an update
/// to another profile (or while the core is down) is remembered as pending
/// for this session and fired once that profile is active and applied.
///
/// A pending intent is bound to the profile fingerprint it was created from
/// (update time plus YAML). Editing, deleting or re-updating the profile
/// replaces or drops the intent, so a stale refresh never fires against a
/// config the user has since changed. Pending intents are session-only by
/// design: they do not survive an app restart, and in Web mode they live in
/// the tab that performed the update.
class ProviderRefreshCoordinator {
  ProviderRefreshCoordinator({
    required MihomoApi? Function() apiProvider,
    required bool Function() coreRunning,
    required List<Profile> Function() profiles,
    required String Function() activeProfileId,
    required void Function(String message) onToast,
    required Future<void> Function() onRefreshed,
    Duration abortRetryDelay = const Duration(seconds: 2),
  }) : _abortRetryDelay = abortRetryDelay,
       _apiProvider = apiProvider,
       _coreRunning = coreRunning,
       _profiles = profiles,
       _activeProfileId = activeProfileId,
       _onToast = onToast,
       _onRefreshed = onRefreshed;

  final MihomoApi? Function() _apiProvider;
  final bool Function() _coreRunning;
  final List<Profile> Function() _profiles;
  final String Function() _activeProfileId;
  final void Function(String message) _onToast;
  final Future<void> Function() _onRefreshed;
  final Duration _abortRetryDelay;

  final Map<String, ({DateTime updatedAt, String yaml})> _pending = {};
  bool _inFlight = false;
  bool _closed = false;
  Timer? _retryTimer;
  int _abortRetries = 0;

  bool get hasPending => _pending.isNotEmpty;

  static ({DateTime updatedAt, String yaml}) _fingerprint(Profile profile) =>
      (updatedAt: profile.updatedAt, yaml: profile.rawYaml);

  /// Records that [profile] was just updated successfully. Fires immediately
  /// when it is the active profile and the core is running; otherwise the
  /// intent stays pending. Pass `trigger: false` when recording a batch
  /// (update-all) and call [tryTrigger] once afterwards, so the active
  /// config refreshes at most once per batch.
  void markUpdated(Profile profile, {bool trigger = true}) {
    if (_closed || !profile.isSubscription) return;
    _pending[profile.id] = _fingerprint(profile);
    _abortRetries = 0;
    if (trigger) tryTrigger();
  }

  /// Drops any pending intent for [profileId] (deleted or manually edited).
  void invalidate(String profileId) => _pending.remove(profileId);

  void clear() {
    _retryTimer?.cancel();
    _pending.clear();
  }

  void close() {
    _closed = true;
    _retryTimer?.cancel();
    _pending.clear();
  }

  Profile? _find(String id) =>
      _profiles().where((p) => p.id == id).firstOrNull;

  /// Fires the pending refresh for the active profile when the core can take
  /// it. Safe to call on every apply/switch/core-start: it no-ops unless a
  /// matching intent is pending and no refresh is already in flight.
  void tryTrigger() {
    if (_closed || _inFlight) return;
    _prune();
    final activeId = _activeProfileId();
    final intent = _pending[activeId];
    if (intent == null) return;
    final profile = _find(activeId);
    if (profile == null || _fingerprint(profile) != intent) {
      _pending.remove(activeId);
      return;
    }
    final api = _apiProvider();
    if (api == null || !_coreRunning()) return;
    _pending.remove(activeId);
    _inFlight = true;
    unawaited(_run(api, profile, intent));
  }

  void _prune() {
    _pending.removeWhere((id, intent) {
      final profile = _find(id);
      return profile == null || _fingerprint(profile) != intent;
    });
  }

  Future<void> _run(
    MihomoApi api,
    Profile profile,
    ({DateTime updatedAt, String yaml}) intent,
  ) async {
    var fulfilled = false;
    try {
      final result = await api.refreshProviders();
      fulfilled = result.aborted.isEmpty;
      if (_closed) return;
      if (result.aborted.isNotEmpty) {
        // The config changed or the core stopped mid-refresh: the intent
        // was not fulfilled, so keep it pending for the next time this
        // profile is active and applied. Not a failure, no toast.
        final current = _find(profile.id);
        if (current != null && _fingerprint(current) == intent) {
          _pending[profile.id] = intent;
          _scheduleAbortRetry(profile.id);
        }
      }
      if (result.updated.isNotEmpty || result.failed.isNotEmpty) {
        _abortRetries = 0;
      }
      if (result.failed.isNotEmpty) {
        _onToast(_failureToast(result.failed));
      }
      if (result.updated.isNotEmpty) {
        await _onRefreshed();
      }
    } on ApiException catch (error) {
      if (_closed) return;
      if (error.statusCode == 503) {
        // Core stopped or the session was replaced between the trigger
        // check and the request: stay pending, silently.
        final current = _find(profile.id);
        if (current != null && _fingerprint(current) == intent) {
          _pending[profile.id] = intent;
        }
      } else {
        fulfilled = true;
        // Never surface raw error text: it could carry a provider URL.
        _onToast('订阅已更新，但 Provider 刷新失败（已保留旧内容）');
      }
    } catch (_) {
      fulfilled = true;
      if (!_closed) {
        _onToast('订阅已更新，但 Provider 刷新失败（已保留旧内容）');
      }
    } finally {
      _inFlight = false;
      if (fulfilled && _pending[profile.id] == intent) {
        // Re-marked with the same fingerprint while in flight: this run
        // already covers that intent.
        _pending.remove(profile.id);
      }
      // A switch during the refresh may have made another profile with a
      // pending intent active, or the same profile may have been updated
      // again with a newer fingerprint; fire either now. An aborted or
      // 503 intent for the same profile waits for its retry/trigger.
      if (!_closed &&
          (_activeProfileId() != profile.id ||
              (_pending[profile.id] != null &&
                  _pending[profile.id] != intent))) {
        tryTrigger();
      }
    }
  }

  static String _failureToast(List<ProviderRefreshFailure> failed) {
    final names = failed.take(3).map((f) => f.name).join('、');
    final suffix = failed.length > 3 ? ' 等' : '';
    return '订阅已更新，但 ${failed.length} 个 Provider 刷新失败：'
        '$names$suffix（已保留旧内容）';
  }
}

extension _AbortRetry on ProviderRefreshCoordinator {
  /// An abort while the same profile stays active usually means a config
  /// mutation held the write lock during the apply phase. Retry a bounded
  /// number of times after a short delay instead of leaving the intent
  /// pending with no future trigger event; a switch away makes the retry
  /// a no-op and the intent simply stays pending.
  void _scheduleAbortRetry(String profileId) {
    if (_activeProfileId() != profileId || _abortRetries >= 3) return;
    _abortRetries++;
    _retryTimer?.cancel();
    _retryTimer = Timer(_abortRetryDelay, tryTrigger);
  }
}
