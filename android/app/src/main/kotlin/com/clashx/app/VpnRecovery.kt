package com.clashx.app

/** One budget belongs to the committed VPN plan. Rebinding an Activity or
 * creating another service instance cannot grant the plan a fresh budget. */
internal class VpnRecovery(pausedBoot: Int? = null, retryBoot: Int? = null, retries: Int = 0) {
    var pausedBoot = pausedBoot
        private set
    var retryBoot = retryBoot
        private set
    var retries = retries
        private set
    private var readyAt = 0L

    init {
        require(retries in 0..3 && (retries == 0) == (retryBoot == null))
        require(pausedBoot == null || retryBoot == null)
    }

    // A missing boot counter is not proof that the device rebooted.
    private fun sameBoot(previous: Int?, boot: Int) =
        previous != null && (boot < 0 || previous < 0 || boot == previous)

    fun mayRestore(boot: Int) = !sameBoot(pausedBoot, boot)
    fun interrupted(boot: Int) = sameBoot(retryBoot, boot)

    fun ready(now: Long) {
        readyAt = now
    }

    fun lost(now: Long) {
        if (now - readyAt >= STABLE_MS) resetRetries()
    }

    fun resetRetries() {
        retryBoot = null
        retries = 0
    }

    fun pause(boot: Int) {
        // Fence automatic starts even if persisting the pause fails.
        resetRetries()
        pausedBoot = boot
    }

    fun nextDelay(boot: Int): Long? {
        if (!mayRestore(boot)) return null
        pausedBoot = null
        if (!interrupted(boot)) resetRetries()
        if (retries < 3) {
            retryBoot = boot
            return 800L shl retries++
        }
        pause(boot)
        return null
    }

    companion object { const val STABLE_MS = 60_000L }
}

internal sealed interface VpnRetry {
    data class Reserved(val delay: Long) : VpnRetry
    data object Paused : VpnRetry
    data object Superseded : VpnRetry
    data object StorageFailure : VpnRetry
}
