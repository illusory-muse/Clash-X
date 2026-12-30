import '../../client/control_client.dart';
import '../../models/models.dart';
import '../../services/android_vpn.dart';
import '../../services/key_value_store.dart';
import 'android_core_session.dart';
import 'core_session.dart';

/// A platform owns rollback for an apply it rejects. Only a subsequent failure
/// to publish the accepted profile needs compensation here, on the same session.
class ProfileTransaction {
  const ProfileTransaction({
    required this.candidate,
    required this.previous,
    required this.commit,
  });

  final String Function() candidate;
  final String Function() previous;
  final ProfileCommit commit;

  Future<void> repairAndroidCatalog() async {
    candidate();
    await commit((stage) => AndroidVpnBridge.repairCatalog(stage.path));
  }

  Future<void> run(LocalCoreSession? session, Profile? active) async {
    final next = candidate();
    if (session == null) {
      await commit();
      return;
    }
    if (session is AndroidCoreSession) {
      final runtime = AndroidRuntime(next, active);
      await commit((stage) => session.publishProfile(runtime, stage.path));
      await session.clearConnectionsAfterChange();
      return;
    }
    final old = previous();
    await commit((stage) async {
      final applied = await session.api.control.replace(next);
      try {
        await stage.publish();
      } on ProfilePublicationUncertain {
        // The durable selection must be reloaded before deciding what to run.
        rethrow;
      } catch (_) {
        if (!session.closed) {
          try {
            await session.api.control.replace(old, expected: applied);
          } catch (_) {
            throw RuntimeUncertain('配置未保存，且内核还原失败。请检查磁盘和内核状态');
          }
        }
        rethrow;
      }
    });
    await session.clearConnectionsAfterChange();
  }
}
