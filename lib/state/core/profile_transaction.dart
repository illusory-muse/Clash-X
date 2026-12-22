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
    await commit(AndroidVpnBridge.repairCatalog);
  }

  Future<void> run(LocalCoreSession? session, Profile? active) async {
    final next = candidate();
    if (session == null) {
      await commit();
      return;
    }
    if (session is AndroidCoreSession) {
      final runtime = AndroidRuntime(next, active);
      await commit((file) => session.publishProfile(runtime, file));
      return;
    }
    final old = previous();
    await session.api.putConfigsPayload(next);
    try {
      await commit();
    } catch (_) {
      if (!session.closed) {
        try {
          await session.api.putConfigsPayload(old);
        } catch (_) {
          throw CoreException('配置未保存，且内核还原失败。请检查磁盘和内核状态');
        }
      }
      rethrow;
    }
  }
}
