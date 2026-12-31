import 'package:clashx/models/models.dart'
    show CoreFailureKind, CoreStartupRejected, CoreStopped;
import 'package:clashx/state/core/core_session.dart' show CoreTarget;
import 'package:clashx/state/core/recovery_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final stopped = CoreStopped('内核已退出');
  RecoveryAction exit(RecoveryPolicy policy, {bool launch = false}) =>
      policy.failure(stopped, launch: launch, cleanupPending: false).action;

  testWidgets('desktop exit budget rolls forward at five minutes', (
    tester,
  ) async {
    final policy = RecoveryPolicy(
      CoreTarget.desktop,
      now: tester.binding.clock.now,
    )..requestStart();
    expect(exit(policy), RecoveryAction.retry);
    await tester.pump(const Duration(minutes: 2));
    expect(exit(policy), RecoveryAction.retry);
    await tester.pump(const Duration(minutes: 3));
    // Only the first exit has aged out, not the entire budget.
    expect(exit(policy), RecoveryAction.retry);
    await tester.pump(const Duration(minutes: 1));
    expect(exit(policy), RecoveryAction.manual);
    expect(policy.describe(stopped), contains('暂停自动重启'));
    policy.requestStart();
    expect(exit(policy), RecoveryAction.retry);
  });

  test('desktop budget counts suspend and uses detection before cleanup', () {
    var now = DateTime.utc(2026);
    final policy = RecoveryPolicy(CoreTarget.desktop, now: () => now);
    expect(exit(policy), RecoveryAction.retry);
    expect(exit(policy), RecoveryAction.retry);
    now = now.add(const Duration(hours: 8));
    expect(exit(policy), RecoveryAction.retry);
    expect(exit(policy), RecoveryAction.retry);
    final detected = now.add(const Duration(seconds: 299));
    now = detected.add(const Duration(seconds: 2));
    expect(
      policy
          .failure(
            stopped,
            launch: false,
            cleanupPending: false,
            detected: detected,
          )
          .action,
      RecoveryAction.manual,
    );
    now = DateTime.utc(2025);
    expect(exit(policy), RecoveryAction.retry);
  });

  test('failed launches are consecutive and separate from runtime exits', () {
    final policy = RecoveryPolicy(CoreTarget.desktop)..requestStart();
    expect(exit(policy), RecoveryAction.retry);
    expect(exit(policy, launch: true), RecoveryAction.retry);
    expect(exit(policy, launch: true), RecoveryAction.retry);
    policy.connected();
    expect(exit(policy), RecoveryAction.retry);
    expect(exit(policy, launch: true), RecoveryAction.retry);
    expect(exit(policy, launch: true), RecoveryAction.retry);
    expect(exit(policy, launch: true), RecoveryAction.manual);
    expect(policy.describe(stopped), isNot(contains('暂停自动重启')));
  });

  test('startup failure kind distinguishes configuration from environment', () {
    final policy = RecoveryPolicy(CoreTarget.desktop)..requestStart();
    expect(
      policy.failure(
        CoreStartupRejected('invalid config', kind: CoreFailureKind.config),
        launch: true,
        cleanupPending: false,
      ),
      (action: RecoveryAction.manual, kind: CoreFailureKind.config),
    );
    expect(
      policy.failure(
        CoreStartupRejected('missing core'),
        launch: true,
        cleanupPending: false,
      ),
      (action: RecoveryAction.manual, kind: CoreFailureKind.environment),
    );
    expect(
      policy.failure(
        const FormatException('bad yaml'),
        launch: true,
        cleanupPending: false,
      ),
      (action: RecoveryAction.manual, kind: CoreFailureKind.config),
    );
  });
}
