package com.clashx.app

import android.content.Context
import kotlin.system.exitProcess

fun main() {
    // The process-wide storage executor outlives a service and the test.
    try {
        verifyPlan()
    } catch (failure: Throwable) {
        failure.printStackTrace()
        exitProcess(1)
    }
    exitProcess(0)
}

private fun verifyPlan() {
    val context = Context(71)
    val prefs = context.preferences
    val epoch = VpnPlan.epoch.get()
    fun restart(): VpnPlan? {
        // Drop the two process-local caches only after the storage queue has
        // completed. Exercise the real decoder against the last disk image.
        prefs.reload()
        for ((name, value) in listOf("loaded" to false, "committed" to null, "last" to null)) {
            VpnPlan::class.java.getDeclaredField(name).apply {
                isAccessible = true
                set(null, value)
            }
        }
        return VpnPlan.load(context)
    }
    // Plans written before the retry fields were introduced remain usable.
    check(prefs.edit().putBoolean("enabled", true).putString("mode", "whitelist")
        .putStringSet("packages", setOf("org.example.maps"))
        .putString("runtime", VpnPlan.PRIMARY).commit())
    val original = requireNotNull(VpnPlan.load(context))
    check(original.mayRestore(context) && !original.interrupted(context))
    val committed = prefs.disk

    // A failed edit leaves stale values in Android's in-process preferences.
    prefs.writable = false
    val replacement = VpnPlan("all", emptySet(), VpnPlan.ALTERNATE)
    check(runCatching { replacement.save(context, epoch) }.isFailure)
    check(prefs.getString("mode", null) == "all")
    check(prefs.disk == committed && VpnPlan.load(context) === original)

    // Losing the VPN process after each retry must not replenish the budget.
    // Every checkpoint must also retain the original routing policy.
    prefs.writable = true
    var current = original
    for (delay in listOf(800L, 1600L, 3200L)) {
        check(current.reserveRetry(context, epoch) == VpnRetry.Reserved(delay))
        current = requireNotNull(restart())
        check(current.mode == original.mode && current.packages == original.packages && current.file == original.file)
        check(current.interrupted(context) && current.mayRestore(context))
    }
    check(current.reserveRetry(context, epoch) == VpnRetry.Paused)
    check(prefs.disk["pausedBoot"] == 71)
    check(prefs.disk - "revision" - "pausedBoot" == committed - "revision") {
        "A failed policy edit leaked into the saved recovery plan"
    }
    current = requireNotNull(restart())
    check(!current.mayRestore(context))
    context.contentResolver++
    check(current.mayRestore(context))
    check(current.reserveRetry(context, epoch) == VpnRetry.Reserved(800L))
    check(!prefs.contains("pausedBoot"))
    context.contentResolver++
    current = requireNotNull(restart())
    check(!current.interrupted(context))
    check(current.reserveRetry(context, epoch) == VpnRetry.Reserved(800L))

    // A stable engine releases the old budget durably.
    check(current.clearRetries(context, epoch) == VpnPlan.Update.SAVED)
    check(!requireNotNull(restart()).interrupted(context))

    // A failed checkpoint pauses automatic retries even in this process.
    current = requireNotNull(VpnPlan.load(context))
    prefs.writable = false
    check(current.reserveRetry(context, epoch) == VpnRetry.StorageFailure)
    check(!current.mayRestore(context))
    prefs.writable = true

    // A pending old recovery/steady-state callback cannot overwrite or
    // reset a newly committed plan.
    replacement.save(context, epoch)
    check(replacement.reserveRetry(context, epoch) == VpnRetry.Reserved(800L))
    val updated = prefs.disk
    check(current.reserveRetry(context, epoch) == VpnRetry.Superseded)
    check(current.clearRetries(context, epoch) == VpnPlan.Update.SUPERSEDED)
    check(prefs.disk == updated && prefs.disk["retries"] == 1)
    check(!prefs.contains("pausedBoot") && prefs.disk["mode"] == "all")

    // OFF arriving inside the pause commit cannot report a successful pause.
    repeat(2) { check(replacement.reserveRetry(context, epoch) is VpnRetry.Reserved) }
    lateinit var off: VpnPlan.Disabled
    prefs.duringCommit = {
        prefs.duringCommit = null
        off = VpnPlan.disable(context)
    }
    check(replacement.reserveRetry(context, epoch) == VpnRetry.Superseded)
    check(off.saved.get())
    check(replacement.reserveRetry(context, epoch) == VpnRetry.Superseded)
    check(restart() == null && prefs.disk["enabled"] == false)

    // OFF keeps the last policy for an explicit tile tap, but automatic
    // restore (load) stays disabled across a process restart.
    val retained = requireNotNull(VpnPlan.loadLast(context))
    check(retained.mode == replacement.mode && retained.packages == replacement.packages &&
        retained.file == replacement.file)
    check(VpnPlan.load(context) == null)
}
