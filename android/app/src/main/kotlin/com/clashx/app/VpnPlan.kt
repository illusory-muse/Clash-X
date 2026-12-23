package com.clashx.app

import android.content.Context
import android.provider.Settings
import android.util.Log
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicLong

/** A committed routing policy points only at a successfully started runtime. */
internal class VpnPlan(
    val mode: String,
    val packages: Set<String>,
    val file: String,
    val recovery: VpnRecovery = VpnRecovery(),
) {
    init {
        require(mode in setOf("all", "whitelist", "blacklist"))
        require(file == PRIMARY || file == ALTERNATE)
        require(packages.none { it.isBlank() } && (mode != "all" || packages.isEmpty()))
    }

    fun save(context: Context, expected: Long) {
        val saved = storage.submit<Boolean> {
            if (epoch.get() != expected) return@submit false
            read(context)
            val ok = write(context, this)
            if (ok) committed = this
            ok
        }.get()
        check(saved && epoch.get() == expected) { "无法保存 VPN 恢复设置或授权已更改" }
    }

    fun mayRestore(context: Context) = recovery.mayRestore(bootCount(context))

    fun nextRetry(context: Context) = recovery.nextDelay { bootCount(context) }

    // Keep the policy and its snapshot intact. Only a successful explicit
    // enable (a new plan) or OFF clears the marker through write().clear().
    fun persistPause(context: Context, expected: Long): Boolean = storage.submit<Boolean> {
        if (epoch.get() != expected || read(context) !== this) return@submit true
        val boot = checkNotNull(recovery.pausedBoot)
        prefs(context).edit().putInt(PAUSED_BOOT, boot).commit()
    }.get()

    // Only the newest OFF/revoke may bring up a replacement local engine.
    class Disabled(val epoch: Long, val saved: Future<Boolean>)

    companion object {
        const val PRIMARY = "runtime.yaml"
        // Only needed if a temporary local fallback is edited while its last
        // working VPN snapshot must remain available for Always-on recovery.
        const val ALTERNATE = "runtime-local.yaml"
        private const val ENABLED = "enabled"
        private const val MODE = "mode"
        private const val PACKAGES = "packages"
        private const val FILE = "runtime"
        private const val PAUSED_BOOT = "pausedBoot"

        private fun bootCount(context: Context): Int = try {
            Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
        } catch (_: RuntimeException) {
            -1
        }

        // Revocation must not wait behind a long native start. Only this small
        // queue touches preferences; the VPN worker awaits a durable result.
        private val storage = Executors.newSingleThreadExecutor()
        val epoch = AtomicLong()
        private var loaded = false
        private var committed: VpnPlan? = null

        private fun prefs(context: Context) = context.getSharedPreferences("vpn_plan", Context.MODE_PRIVATE)

        private fun write(context: Context, plan: VpnPlan?): Boolean {
            // commit() may change the in-memory prefs even on failure. Always
            // force a fresh disk write on retry and read only committed values.
            val edit = prefs(context).edit().clear()
                .putString("revision", UUID.randomUUID().toString())
                .putBoolean(ENABLED, plan != null)
            if (plan != null) {
                edit.putString(MODE, plan.mode)
                    .putStringSet(PACKAGES, plan.packages)
                    .putString(FILE, plan.file)
            }
            return edit.commit()
        }

        @Synchronized
        fun disable(context: Context): Disabled {
            val next = epoch.incrementAndGet()
            val saved = storage.submit<Boolean> {
                // Even if persistence fails, never re-enable in this process.
                committed = null
                loaded = true
                // If the filesystem cannot write a replacement (e.g. ENOSPC),
                // removing this dedicated plan also means "do not restore".
                write(context, null) || context.deleteSharedPreferences("vpn_plan")
            }
            return Disabled(next, saved)
        }

        // A reader that observed the new epoch must also queue behind its
        // disable. Never hold this lock while waiting for storage.
        fun load(context: Context): VpnPlan? = synchronized(this) {
            storage.submit<VpnPlan?> { read(context) }
        }.get()

        private fun read(context: Context): VpnPlan? {
            if (loaded) return committed
            val saved = prefs(context)
            try {
                if (saved.getBoolean(ENABLED, false)) {
                    committed = VpnPlan(
                        requireNotNull(saved.getString(MODE, null)),
                        requireNotNull(saved.getStringSet(PACKAGES, null)).toSet(),
                        requireNotNull(saved.getString(FILE, null)),
                        VpnRecovery(if (saved.contains(PAUSED_BOOT)) saved.getInt(PAUSED_BOOT, -1) else null),
                    )
                }
            } catch (_: ClassCastException) {
                Log.w("VpnPlan", "VPN 恢复设置类型无效，请手动开启")
            } catch (_: IllegalArgumentException) {
                Log.w("VpnPlan", "VPN 恢复设置无效，请手动开启")
            }
            loaded = true
            return committed
        }
    }
}
