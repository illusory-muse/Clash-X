package com.clashx.app

// Run from android/ with a JDK and Kotlin installed.
// kotlinc app/src/main/kotlin/com/clashx/app/VpnRecovery.kt test/VpnRecoveryTest.kt -include-runtime -d /tmp/clashx-recovery-test.jar
// java -jar /tmp/clashx-recovery-test.jar
fun main() {
    val boot = 12
    val expected = listOf(800L, 1600L, 3200L)
    val plan = VpnRecovery()
    check(plan.mayRestore(boot))
    // A successful bind followed by an immediate crash still consumes budget.
    for ((index, delay) in expected.withIndex()) {
        val ready = index * 5000L
        plan.ready(ready)
        plan.lost(ready + 1000L)
        check(plan.nextDelay(boot) == delay)
    }
    plan.ready(20_000L)
    plan.lost(20_500L)
    check(plan.nextDelay(boot) == null)
    // Failed storage, Activity recreation and automatic reattach cannot reset it.
    repeat(5) { check(!plan.mayRestore(boot)) }
    check(plan.pausedBoot == boot)
    val reloaded = VpnRecovery(plan.pausedBoot)
    check(!reloaded.mayRestore(boot))
    check(!reloaded.mayRestore(-1))
    check(reloaded.nextDelay(boot) == null && reloaded.nextDelay(-1) == null)
    check(reloaded.mayRestore(boot + 1))
    check(!VpnRecovery(-1).mayRestore(boot + 1))

    // A missing counter must not reset a partially exhausted budget.
    val interrupted = VpnRecovery(retryBoot = boot, retries = 2)
    check(interrupted.interrupted(-1))
    check(interrupted.nextDelay(-1) == 3200L)
    check(interrupted.nextDelay(boot) == null)
    check(VpnRecovery(retryBoot = boot, retries = 2).nextDelay(boot + 1) == 800L)
    check(runCatching { VpnRecovery(retryBoot = boot, retries = -1) }.isFailure)
    check(runCatching { VpnRecovery(retryBoot = boot, retries = 4) }.isFailure)

    // An explicit enable creates a new plan even on the same boot.
    val manual = VpnRecovery()
    check(manual.mayRestore(boot))
    check(manual.nextDelay(boot) == 800L)
    manual.ready(100L)
    manual.lost(60_099L)
    check(manual.nextDelay(boot) == 1600L)
    manual.ready(70_000L)
    manual.lost(130_000L)
    check(manual.nextDelay(boot) == 800L)
    // Failed binds never reach ready(). They exhaust the remaining attempts.
    check(manual.nextDelay(boot) == 1600L)
    check(manual.nextDelay(boot) == 3200L)
    check(manual.nextDelay(boot) == null)
    check(!manual.mayRestore(boot))
}
