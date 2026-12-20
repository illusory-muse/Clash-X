import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/restart_backoff.dart';
import 'core_session.dart';

/// Each watch owns its timer and failure counter. Even when the API address is
/// reused (Android VPN transitions), a cancelled watch cannot report a loss.
class CoreSupervisor {
  final _backoff = RestartBackoff();
  int _generation = 0;
  int get generation => _generation;
  Timer? _watch;
  Timer? _retry;

  void watch(
    CoreSession session, {
    required void Function(Object error) onLost,
    required void Function(CoreStatus status) onHealthy,
  }) {
    cancel();
    _backoff.reset();
    var failures = 0;
    var checking = false;
    _watch = Timer.periodic(const Duration(seconds: 5), (timer) async {
      if (checking) return;
      checking = true;
      final CoreStatus status;
      try {
        status = await session.checkHealth().timeout(
          const Duration(seconds: 4),
        );
      } catch (error) {
        if (!timer.isActive) return;
        if (error is CoreStopped || ++failures >= 2) {
          timer.cancel();
          onLost(error);
        }
        return;
      } finally {
        checking = false;
      }
      if (!timer.isActive) return;
      failures = 0;
      onHealthy(status);
    });
  }

  void retry(VoidCallback restart) {
    _retry?.cancel();
    _retry = Timer(_backoff.nextDelay(), restart);
  }

  void cancel() {
    _generation++;
    _watch?.cancel();
    _retry?.cancel();
  }
}
