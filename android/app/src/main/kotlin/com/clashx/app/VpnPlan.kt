package com.clashx.app

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import java.net.InetAddress
import java.net.ServerSocket
import java.security.SecureRandom

/** Only the last successfully applied routing policy is restartable without Flutter. */
internal class VpnPlan(
    val mixedPort: Int,
    val mode: String,
    val packages: List<String>,
) {
    fun save(context: Context) {
        prefs(context).edit()
            .putBoolean(ENABLED, true)
            .putInt(PORT, mixedPort)
            .putString(MODE, mode)
            .putStringSet(PACKAGES, packages.toSet())
            .apply()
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

    companion object {
        private const val ENABLED = "enabled"
        private const val MODE = "mode"
        private const val PACKAGES = "packages"
        private const val PORT = "mixedPort"

        private fun prefs(context: Context): SharedPreferences =
            context.getSharedPreferences("vpn_plan", Context.MODE_PRIVATE)

        fun disable(context: Context) {
            prefs(context).edit().clear().putBoolean(ENABLED, false).apply()
        }

        fun requested(context: Context): Boolean? = prefs(context).let {
            if (it.contains(ENABLED)) it.getBoolean(ENABLED, false) else null
        }

        fun load(context: Context): VpnPlan? {
            val saved = prefs(context)
            if (!saved.getBoolean(ENABLED, false)) return null
            val port = saved.getInt(PORT, 0)
            val mode = saved.getString(MODE, null) ?: return null
            val packages = saved.getStringSet(PACKAGES, null) ?: return null
            if (port !in 1..65535 || mode !in listOf("all", "whitelist", "blacklist")) return null
            return VpnPlan(port, mode, packages.toList())
        }
    }
}
