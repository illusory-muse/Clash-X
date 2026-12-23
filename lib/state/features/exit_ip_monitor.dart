import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';
import '../../utils/format.dart';

/// Serializes exit-IP probes, retries transient failures after startup, and
/// invalidates stale in-flight results when the core session changes.
class ExitIpMonitor {
  ExitIpMonitor({
    required MihomoApi? Function() apiProvider,
    required bool Function() canProbe,
    required bool Function() probeDirect,
    required VoidCallback onChanged,
    required void Function(String message) onToast,
  }) : _apiProvider = apiProvider,
       _canProbe = canProbe,
       _probeDirect = probeDirect,
       _onChanged = onChanged,
       _onToast = onToast;

  final MihomoApi? Function() _apiProvider;
  final bool Function() _canProbe;
  final bool Function() _probeDirect;
  final VoidCallback _onChanged;
  final void Function(String message) _onToast;

  ExitIpInfo? info;
  bool checking = false;
  String? error;
  Timer? _timer;
  bool _pending = false;
  bool _disposed = false;
  int _epoch = 0;
  int get epoch => _epoch;

  Future<void> autoCheck() =>
      _check(silent: true, retries: const [500, 800, 1200, 1600]);

  Future<void> check({bool silent = false}) => _check(silent: silent);

  Future<void> _check({
    required bool silent,
    List<int> retries = const [],
  }) async {
    if (checking || _disposed) return;
    final api = _apiProvider();
    if (!_canProbe() || api == null) {
      if (!silent) _onToast('内核未运行');
      return;
    }
    // An immediate check also satisfies a pending refresh on this route.
    _timer?.cancel();
    _timer = null;
    final epoch = ++_epoch;
    final direct = _probeDirect();
    checking = true;
    error = null;
    _onChanged();
    try {
      for (var attempt = 0; _isCurrent(epoch); attempt++) {
        ExitIpInfo result;
        try {
          result = await api.checkExitIp(direct: direct);
        } catch (e) {
          if (!_isCurrent(epoch)) return;
          if (attempt < retries.length) {
            await Future<void>.delayed(
              Duration(milliseconds: retries[attempt]),
            );
            continue;
          }
          info = null;
          error = errorText(e);
          if (!silent) _onToast(error!);
          return;
        }
        if (!_isCurrent(epoch)) return;
        info = result;
        return;
      }
    } finally {
      if (epoch == _epoch) {
        checking = false;
        if (_pending) {
          _pending = false;
          schedule(120);
        }
        _onChanged();
      }
    }
  }

  void schedule([int delayMs = 450]) {
    if (_disposed) return;
    if (checking) {
      // Retire the old result immediately, but let the request finish before
      // issuing one probe for the latest route.
      _pending = true;
      return;
    }
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delayMs), () {
      _timer = null;
      unawaited(check(silent: true));
    });
  }

  bool _isCurrent(int epoch) => epoch == _epoch && !_pending && _canProbe();

  /// Cancels scheduled work and makes in-flight probe results stale.
  void invalidate({bool keepResult = false}) {
    _timer?.cancel();
    _timer = null;
    _pending = false;
    checking = false;
    _epoch++;
    if (!keepResult) info = null;
    error = null;
  }

  void dispose() {
    _disposed = true;
    invalidate();
  }
}
