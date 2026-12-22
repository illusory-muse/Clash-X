import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../services/mihomo_api.dart';
import '../../models/profile_catalog.dart';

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
  const CoreStatus(this.version, {this.vpnActive = false, this.mixedPort});

  final String version;
  final bool vpnActive;
  final int? mixedPort;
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
      return CoreStatus(version, mixedPort: mixedPort);
    } on TimeoutException {
      throw ApiException.timeout();
    }
  }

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

/// Only local sessions accept unversioned runtime commands. Hosted writes
/// always require the server's catalog revision.
abstract class LocalCoreSession extends CoreSession {
  LocalCoreSession(super.api, {super.mixedPort, super.configuredMixedPort});

  Future<void> setMode(String mode) => api.patchConfigs({'mode': mode});
}

class WebCoreSession extends CoreSession {
  WebCoreSession(super.api);

  @override
  Future<CoreStatus> start(VoidCallback onExit) async {
    final status = await checkHealth();
    final snapshot = await api.getProfiles();
    if (snapshot == null) throw ApiException('服务器未返回配置库');
    catalog = snapshot;
    return status;
  }

  late final ProfileCatalog catalog;

  @override
  Future<void> stop({required bool fast}) async {
    // Closing a browser session must never stop the hosted daemon.
  }
}
