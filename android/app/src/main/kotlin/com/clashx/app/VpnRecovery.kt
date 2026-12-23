package com.clashx.app

/** One budget belongs to the committed VPN plan. Rebinding an Activity or
 * creating another service instance cannot grant the plan a fresh budget. */
internal class VpnRecovery(pausedBoot: Int? = null) {
    var pausedBoot = pausedBoot
        private set
    private var retries = 0
    private var readyAt = 0L

    fun mayRestore(boot: Int): Boolean {
        val paused = pausedBoot ?: return true
        // If Android cannot report a boot count, require an explicit new plan.
        return boot >= 0 && paused >= 0 && boot != paused
    }

    fun ready(now: Long) {
        readyAt = now
    }

    fun lost(now: Long) {
        if (now - readyAt >= 60_000L) retries = 0
    }

    fun nextDelay(boot: () -> Int): Long? {
        if (retries < 3) return 800L shl retries++
        // Fence automatic starts even if persisting the pause fails.
        pausedBoot = boot()
        return null
    }
}
