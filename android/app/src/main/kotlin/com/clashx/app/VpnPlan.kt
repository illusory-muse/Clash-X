package com.clashx.app

import android.content.Context
import android.util.Base64
import java.net.InetAddress
import java.net.ServerSocket
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicLong

/** A committed routing policy points only at a successfully started runtime. */
internal class VpnPlan(
    val mixedPort: Int,
    val mode: String,
    val packages: Set<String>,
    val file: String,
) {
    init {
        require(mixedPort in 1..65535 && mode in setOf("all", "whitelist", "blacklist"))
        require(file == PRIMARY || file == ALTERNATE)
        require(packages.none { it.isBlank() } && (mode != "all" || packages.isEmpty()))
    }

    fun newEndpoint(): CoreEndpoint {
        val host = InetAddress.getByName("127.0.0.1")
        val port = ServerSocket(0, 1, host).use { first ->
            if (first.localPort != mixedPort) first.localPort
            else ServerSocket(0, 1, host).use { it.localPort }
        }
        val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
        return CoreEndpoint("127.0.0.1:$port", Base64.encodeToString(bytes, Base64.NO_WRAP or Base64.URL_SAFE), mixedPort)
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

    companion object {
        const val PRIMARY = "runtime.yaml"
        // Only needed if a temporary local fallback is edited while its last
        // working VPN snapshot must remain available for Always-on recovery.
        const val ALTERNATE = "runtime-local.yaml"
        private const val ENABLED = "enabled"
        private const val MODE = "mode"
        private const val PACKAGES = "packages"
        private const val PORT = "mixedPort"
        private const val FILE = "runtime"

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
                edit.putInt(PORT, plan.mixedPort)
                    .putString(MODE, plan.mode)
                    .putStringSet(PACKAGES, plan.packages)
                    .putString(FILE, plan.file)
            }
            return edit.commit()
        }

        fun disable(context: Context): Future<Boolean> {
            epoch.incrementAndGet()
            return storage.submit<Boolean> {
                // Even if persistence fails, never re-enable in this process.
                committed = null
                loaded = true
                // If the filesystem cannot write a replacement (e.g. ENOSPC),
                // removing this dedicated plan also means "do not restore".
                write(context, null) || context.deleteSharedPreferences("vpn_plan")
            }
        }

        fun load(context: Context): VpnPlan? = storage.submit<VpnPlan?> { read(context) }.get()

        private fun read(context: Context): VpnPlan? {
            if (loaded) return committed
            val saved = prefs(context)
            if (saved.getBoolean(ENABLED, false)) {
                committed = VpnPlan(
                    saved.getInt(PORT, 0),
                    requireNotNull(saved.getString(MODE, null)),
                    requireNotNull(saved.getStringSet(PACKAGES, null)).toSet(),
                    // v0.3.13 had one fixed runtime path.
                    requireNotNull(saved.getString(FILE, PRIMARY)),
                )
            }
            loaded = true
            return committed
        }
    }
}
