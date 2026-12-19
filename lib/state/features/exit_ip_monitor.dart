import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';

/// Serializes exit-IP probes, retries transient failures after startup, and
/// invalidates stale in-flight results when the core session changes.
class ExitIpMonitor {
  ExitIpMonitor({
    required MihomoApi? Function() apiProvider,
    required bool Function() canProbe,
    required bool Function() probeDirect,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
    required String Function(Object error) describeError,
  }) : _apiProvider = apiProvider,
       _canProbe = canProbe,
       _probeDirect = probeDirect,
       _onChanged = onChanged,
       _onToast = onToast,
       _describeError = describeError;

  final MihomoApi? Function() _apiProvider;
  final bool Function() _canProbe;
  final bool Function() _probeDirect;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;
  final String Function(Object error) _describeError;

  ExitIpInfo? info;
  bool checking = false;
  String? error;
  Timer? _timer;
  bool _pending = false;
  bool _disposed = false;
  int _epoch = 0;

  Future<void> autoCheck() async {
    if (checking) {
      _pending = true;
      return;
    }
    final api = _apiProvider();
    if (!_canProbe() || api == null) return;
    final epoch = _epoch;
    checking = true;
    error = null;
    _onChanged();
    Object? lastError;
    try {
      const delays = [0, 500, 800, 1200, 1600];
      for (final delay in delays) {
        if (!_isCurrent(epoch)) return;
        if (delay > 0) {
          await Future<void>.delayed(Duration(milliseconds: delay));
        }
        if (!_isCurrent(epoch)) return;
        final direct = _probeDirect();
        try {
          final result = await api.checkExitIp(direct: direct);
          if (!_isCurrent(epoch)) return;
          if (direct != _probeDirect()) {
            _pending = true;
            return;
          }
          info = result;
          error = null;
          lastError = null;
          break;
        } catch (e) {
          lastError = e;
        }
      }
      if (epoch != _epoch) return;
      if (lastError != null) {
        error = lastError is ExitIpException
            ? lastError.message
            : _describeError(lastError);
      }
    } finally {
      if (epoch == _epoch) {
        checking = false;
        _onChanged();
        _rescheduleIfPending();
      }
    }
  }

  Future<void> check({bool silent = false}) async {
    if (checking) {
      _pending = true;
      return;
    }
    final api = _apiProvider();
    if (!_canProbe() || api == null) {
      if (!silent) _onToast('内核未运行');
      return;
    }
    final epoch = _epoch;
    checking = true;
    error = null;
    _onChanged();
    final direct = _probeDirect();
    try {
      final result = await api.checkExitIp(direct: direct);
      if (!_isCurrent(epoch)) return;
      if (direct != _probeDirect()) {
        _pending = true;
        return;
      }
      info = result;
    } on ExitIpException catch (e) {
      if (!_isCurrent(epoch)) return;
      if (direct != _probeDirect()) {
        _pending = true;
        return;
      }
      error = e.message;
      if (!silent) _onToast(e.message);
    } catch (e) {
      if (!_isCurrent(epoch)) return;
      if (direct != _probeDirect()) {
        _pending = true;
        return;
      }
      error = _describeError(e);
      if (!silent) _onToast(error!);
    } finally {
      if (epoch == _epoch) {
        checking = false;
        _onChanged();
        _rescheduleIfPending();
      }
    }
  }

  void schedule([int delayMs = 450]) {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delayMs), () {
      _timer = null;
      if (_disposed) return;
      unawaited(check(silent: true));
    });
  }

  bool _isCurrent(int epoch) =>
      !_disposed && epoch == _epoch && _canProbe();

  void _rescheduleIfPending() {
    if (_disposed) return;
    if (_pending && _canProbe()) {
      _pending = false;
      schedule(120);
    }
  }

  /// Cancels scheduled work and makes in-flight probe results stale.
  void invalidate() {
    _timer?.cancel();
    _timer = null;
    _pending = false;
    checking = false;
    _epoch++;
  }

  void clear() {
    invalidate();
    info = null;
    error = null;
    checking = false;
  }

  void dispose() {
    _disposed = true;
    invalidate();
  }
}
