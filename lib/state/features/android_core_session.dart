import 'dart:async';

import '../../services/android_vpn.dart';
import '../../services/mihomo_api.dart';
import '../../services/platform_adapter.dart';

typedef AndroidCoreReady = ({String version, AndroidVpnState state});

/// Owns the Android native-core lifecycle protocol: starting the local core,
/// toggling VPN TUN, waiting for a specific core generation, and safely
/// applying a rewritten runtime YAML with rollback on failure.
class AndroidCoreSession {
  AndroidCoreSession({
    required this.homeDir,
    required this.runtimePath,
    required this.controller,
    required this.secret,
    required this.api,
  });

  final String homeDir;
  final String runtimePath;
  final String controller;
  final String secret;
  final MihomoApi api;

  Future<AndroidVpnState> getState() => AndroidVpnBridge.getState();

  Future<void> startLocal({
    required String perAppMode,
    required List<String> packages,
  }) {
    return AndroidVpnBridge.startCore(
      homeDir: homeDir,
      configPath: runtimePath,
      controller: controller,
      secret: secret,
      perAppMode: perAppMode,
      packages: packages,
    );
  }

  Future<void> setVpnEnabled(
    bool enabled, {
    required String perAppMode,
    required List<String> packages,
  }) {
    return AndroidVpnBridge.setVpnEnabled(
      enabled,
      perAppMode: perAppMode,
      packages: packages,
    );
  }

  Future<void> stop() => AndroidVpnBridge.stopVpn();

  Future<String> waitReady({
    required bool expectVpn,
    int? afterGeneration,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final deadline = DateTime.now().add(timeout);
    String? lastError;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final state = await getState();
      if (state.error != null && state.error!.isNotEmpty) {
        lastError = state.error;
        break;
      }
      if (!state.running && !state.started) {
        lastError = '内核服务已停止';
        break;
      }
      if (!state.started) continue;
      if (afterGeneration != null && state.generation <= afterGeneration) {
        continue;
      }
      try {
        final version = await api.getVersion().timeout(
          const Duration(seconds: 2),
        );
        if (state.vpnActive == expectVpn) return version;
      } catch (e) {
        lastError = e.toString();
      }
    }
    throw Exception(lastError ?? '内核启动超时');
  }

  Future<AndroidCoreReady> _waitAndRead({
    required bool expectVpn,
    required int afterGeneration,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final version = await waitReady(
      expectVpn: expectVpn,
      afterGeneration: afterGeneration,
      timeout: timeout,
    );
    return (version: version, state: await getState());
  }

  /// Rewrites the runtime YAML and restarts the native core (re-establishing
  /// the VPN TUN when active). Restores the previous config on failure.
  Future<AndroidCoreReady> applyRuntimeYaml({
    required String yaml,
    required String perAppMode,
    required List<String> packages,
  }) async {
    final previous = await PlatformAdapter.readText(runtimePath);
    await PlatformAdapter.writeText(runtimePath, yaml);
    final before = await getState();
    final wasVpn = before.vpnActive;
    try {
      if (wasVpn) {
        await setVpnEnabled(false, perAppMode: perAppMode, packages: packages);
        await waitReady(
          expectVpn: false,
          afterGeneration: before.generation,
        );
        final mid = await getState();
        await setVpnEnabled(true, perAppMode: perAppMode, packages: packages);
        return await _waitAndRead(
          expectVpn: true,
          afterGeneration: mid.generation,
        );
      }
      await startLocal(perAppMode: perAppMode, packages: packages);
      return await _waitAndRead(
        expectVpn: false,
        afterGeneration: before.generation,
      );
    } catch (_) {
      if (previous != null && previous != yaml) {
        try {
          final beforeRestore = await getState();
          await PlatformAdapter.writeText(runtimePath, previous);
          await startLocal(perAppMode: perAppMode, packages: packages);
          await waitReady(
            expectVpn: false,
            afterGeneration: beforeRestore.generation,
            timeout: const Duration(seconds: 15),
          );
          if (wasVpn) {
            final rolledBack = await getState();
            await setVpnEnabled(
              true,
              perAppMode: perAppMode,
              packages: packages,
            );
            await waitReady(
              expectVpn: true,
              afterGeneration: rolledBack.generation,
              timeout: const Duration(seconds: 20),
            );
          }
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<AndroidCoreReady> restartVpn({
    required String perAppMode,
    required List<String> packages,
  }) async {
    final before = await getState();
    if (!before.vpnActive) {
      return (version: '', state: before);
    }
    await setVpnEnabled(false, perAppMode: perAppMode, packages: packages);
    await waitReady(expectVpn: false, afterGeneration: before.generation);
    final mid = await getState();
    await setVpnEnabled(true, perAppMode: perAppMode, packages: packages);
    return _waitAndRead(expectVpn: true, afterGeneration: mid.generation);
  }
}
