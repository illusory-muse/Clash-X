import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../services/mihomo_api.dart';

enum CoreTarget {
  desktop,
  android,
  web;

  static CoreTarget get current {
    if (kIsWeb) return web;
    return defaultTargetPlatform == TargetPlatform.android ? android : desktop;
  }
}

class CoreStatus {
  const CoreStatus(this.version, {this.vpnActive = false});

  final String version;
  final bool vpnActive;
}

/// One connection attempt owns one API client, including during startup.
abstract class CoreSession {
  CoreSession(this.api, {this.mixedPort, this.configuredMixedPort});

  final MihomoApi api;
  final int? mixedPort;

  /// The port requested by the profile, before any fallback was chosen.
  final int? configuredMixedPort;
  int? get pid => null;
  Future<void>? _stopping;
  bool _closed = false;
  bool get closed => _closed;

  Future<CoreStatus> start(VoidCallback onExit);

  Future<CoreStatus> checkHealth() async {
    try {
      final version = await api.getVersion().timeout(
        const Duration(seconds: 3),
      );
      return CoreStatus(version);
    } on TimeoutException {
      throw ApiException.timeout();
    }
  }

  Future<void> applyConfig(String yaml) => api.putConfigsPayload(yaml);

  Future<void> setMode(String mode) => api.patchConfigs({'mode': mode});

  /// Release the client and cancel pending work without stopping the service.
  void detach() {
    if (_closed) return;
    _closed = true;
    api.close();
  }

  Future<void> close({bool fast = false}) {
    detach();
    return _stopping ??= _stop(fast);
  }

  Future<void> _stop(bool fast) async {
    try {
      await Future.sync(() => stop(fast: fast));
    } catch (_) {
      _stopping = null;
      rethrow;
    }
  }

  @protected
  Future<void> stop({required bool fast});
}

class WebCoreSession extends CoreSession {
  WebCoreSession(super.api);

  @override
  Future<CoreStatus> start(VoidCallback onExit) => checkHealth();

  @override
  Future<void> stop({required bool fast}) async {
    // Closing a browser session must never stop the hosted daemon.
  }
}

/// The platform confirmed that the native core is no longer running.
class CoreStopped extends CoreException {
  CoreStopped(super.message);
}
