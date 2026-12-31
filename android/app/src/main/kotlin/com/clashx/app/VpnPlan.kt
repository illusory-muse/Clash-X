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
            if (ok) {
                committed = this
                last = this
            }
            ok
        }.get()
        check(saved && epoch.get() == expected) { "无法保存 VPN 恢复设置或授权已更改" }
    }

    fun mayRestore(context: Context) = recovery.mayRestore(bootCount(context))

    fun interrupted(context: Context) = recovery.interrupted(bootCount(context))

    /** Charge before scheduling. Losing the VPN process mid-attempt must not
     * let Always-on or a new Activity start over with a fresh budget. */
    fun reserveRetry(context: Context, expected: Long): VpnRetry {
        val boot = bootCount(context)
        var delay: Long? = null
        return when (updateRecovery(context, expected) { delay = recovery.nextDelay(boot) }) {
            Update.SAVED -> delay?.let { VpnRetry.Reserved(it) } ?: VpnRetry.Paused
            Update.SUPERSEDED -> VpnRetry.Superseded
            Update.FAILED -> {
                recovery.pause(boot)
                VpnRetry.StorageFailure
            }
        }
    }

    fun clearRetries(context: Context, expected: Long) =
        updateRecovery(context, expected) { recovery.resetRetries() }

    enum class Update { SAVED, FAILED, SUPERSEDED }

    private fun updateRecovery(context: Context, expected: Long, change: () -> Unit): Update {
        val result = try {
            storage.submit<Update> {
                if (epoch.get() != expected || read(context) !== this) return@submit Update.SUPERSEDED
                change()
                // Even a failed SharedPreferences commit updates its memory
                // map. Never merge recovery fields into a rejected policy.
                if (write(context, this)) Update.SAVED else Update.FAILED
            }.get()
        } catch (_: Exception) {
            Update.FAILED
        }
        // OFF/revoke may have advanced the epoch during the disk commit.
        return if (epoch.get() == expected) result else Update.SUPERSEDED
    }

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
        private const val RETRY_BOOT = "retryBoot"
        private const val RETRIES = "retries"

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
        private var last: VpnPlan? = null

        private fun prefs(context: Context) = context.getSharedPreferences("vpn_plan", Context.MODE_PRIVATE)

        private fun write(context: Context, plan: VpnPlan?, enabled: Boolean = plan != null): Boolean {
            // commit() may change the in-memory prefs even on failure. Always
            // force a fresh disk write on retry and read only committed values.
            // A disabled plan keeps its fields: automatic restore obeys
            // ENABLED, while an explicit tile tap can re-enable the last plan.
            val edit = prefs(context).edit().clear()
                .putString("revision", UUID.randomUUID().toString())
                .putBoolean(ENABLED, enabled)
            if (plan != null) {
                edit.putString(MODE, plan.mode)
                    .putStringSet(PACKAGES, plan.packages)
                    .putString(FILE, plan.file)
                plan.recovery.pausedBoot?.let { edit.putInt(PAUSED_BOOT, it) }
                plan.recovery.retryBoot?.let {
                    edit.putInt(RETRY_BOOT, it).putInt(RETRIES, plan.recovery.retries)
                }
            }
            return edit.commit()
        }

        @Synchronized
        fun disable(context: Context): Disabled {
            val next = epoch.incrementAndGet()
            val saved = storage.submit<Boolean> {
                // Even if persistence fails, never re-enable in this process.
                read(context)
                committed = null
                loaded = true
                // If the filesystem cannot write a replacement (e.g. ENOSPC),
                // removing this dedicated plan also means "do not restore".
                write(context, last, enabled = false) ||
                    context.deleteSharedPreferences("vpn_plan")
            }
            return Disabled(next, saved)
        }

        // A reader that observed the new epoch must also queue behind its
        // disable. Never hold this lock while waiting for storage.
        fun load(context: Context): VpnPlan? = synchronized(this) {
            storage.submit<VpnPlan?> { read(context) }
        }.get()

        /** Last committed policy even while disabled, for an explicit tile
         * tap. Automatic restore must use [load], which obeys ENABLED. */
        fun loadLast(context: Context): VpnPlan? = synchronized(this) {
            storage.submit<VpnPlan?> {
                read(context)
                last
            }
        }.get()

        private fun read(context: Context): VpnPlan? {
            if (loaded) return committed
            val saved = prefs(context)
            try {
                if (saved.contains(MODE)) {
                    last = VpnPlan(
                        requireNotNull(saved.getString(MODE, null)),
                        requireNotNull(saved.getStringSet(PACKAGES, null)).toSet(),
                        requireNotNull(saved.getString(FILE, null)),
                        VpnRecovery(
                            if (saved.contains(PAUSED_BOOT)) saved.getInt(PAUSED_BOOT, -1) else null,
                            if (saved.contains(RETRY_BOOT)) saved.getInt(RETRY_BOOT, -1) else null,
                            saved.getInt(RETRIES, 0),
                        ),
                    )
                    if (saved.getBoolean(ENABLED, false)) committed = last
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
