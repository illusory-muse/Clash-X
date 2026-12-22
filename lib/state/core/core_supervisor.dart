import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/restart_backoff.dart';
import '../../models/models.dart' show CoreStopped;
import 'core_session.dart';

/// Each watch owns its timer and failure counter. Even when the API address is
/// reused (Android VPN transitions), a cancelled watch cannot report a loss.
class CoreSupervisor {
  final _backoff = RestartBackoff();
  int _generation = 0;
  int get generation => _generation;
  Timer? _watch;
  Timer? _retry;
  VoidCallback? _probe;

  void probe() => _probe?.call();

  void watch(
    CoreSession session, {
    required void Function(Object error) onLost,
    required ValueChanged<String>? diagnostic,
    required void Function(CoreStatus status) onHealthy,
    required VoidCallback onStable,
  }) {
    cancel();
    var healthyChecks = 0;
    var failures = 0;
    var checking = false;
    final generation = _generation;
    _probe = () async {
      if (checking) return;
      checking = true;
      final CoreStatus status;
      try {
        status = await session.checkHealth().timeout(
          const Duration(seconds: 5),
        );
      } catch (error) {
        if (generation != _generation) return;
        healthyChecks = 0;
        failures++;
        // Losing the control connection is not evidence that forwarding stopped.
        if (error is CoreStopped ||
            (session is WebCoreSession && failures >= 2)) {
          _watch!.cancel();
          _probe = null;
          onLost(error);
        } else if (failures == 2) {
          diagnostic?.call('内核控制接口暂时无响应，保留现有代理并继续检测');
        }
        return;
      } finally {
        checking = false;
      }
      if (generation != _generation) return;
      if (failures >= 2) diagnostic?.call('内核控制接口已恢复');
      failures = 0;
      if (++healthyChecks == 3) {
        _backoff.reset();
        onStable();
      }
      onHealthy(status);
    };
    _watch = Timer.periodic(const Duration(seconds: 5), (_) => probe());
  }

  void retry(VoidCallback restart) {
    _retry?.cancel();
    _retry = Timer(_backoff.nextDelay(), restart);
  }

  void cancel() {
    _generation++;
    _probe = null;
    _watch?.cancel();
    _retry?.cancel();
  }
}
