package com.clashx.app

import android.util.Base64
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.Proxy
import java.net.ServerSocket
import java.net.URL
import java.security.SecureRandom

/** Controller credentials are delivered only via private IPC, never in Intents or YAML. */
internal class CoreEndpoint(val controller: String, val secret: String, val mixedPort: Int? = null) {
    init {
        val port = controller.substringAfterLast(':').toIntOrNull()
        require(port != null && port in 1..65535 && controller == "127.0.0.1:$port")
        require(secret.isNotBlank() && (mixedPort == null || mixedPort in 1..65535 && mixedPort != port))
    }

    companion object {
        /** No Activity exists to supply controller credentials on Always-on recovery. */
        fun forRecovery(): CoreEndpoint {
            val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
            val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
            return CoreEndpoint("127.0.0.1:$port", Base64.encodeToString(bytes, Base64.NO_WRAP or Base64.URL_SAFE))
        }
    }

    fun setMode(mode: String) {
        require(mode in setOf("rule", "global", "direct"))
        val http = URL("http://$controller/cx/mode").openConnection(Proxy.NO_PROXY) as HttpURLConnection
        try {
            http.connectTimeout = 1000
            http.readTimeout = 3000
            http.instanceFollowRedirects = false
            http.requestMethod = "POST"
            http.setRequestProperty("Authorization", "Bearer $secret")
            http.setRequestProperty("Content-Type", "application/json")
            http.doOutput = true
            val body = "{\"mode\":\"$mode\"}".toByteArray()
            http.setFixedLengthStreamingMode(body.size)
            http.outputStream.use { it.write(body) }
            check(http.responseCode == HttpURLConnection.HTTP_OK)
        } finally {
            http.disconnect()
        }
    }
}

/** Only the service worker publishes a new snapshot. UI reads never acquire a lease. */
internal class CoreRuntime(
    val service: ClashXVpnService? = null,
    val endpoint: CoreEndpoint? = null,
    val plan: VpnPlan? = null,
    val error: String? = null,
    val epoch: Long = VpnPlan.epoch.get(),
) {
    init {
        require(endpoint == null || endpoint.mixedPort != null)
    }

    // Revoke/off and onDestroy can invalidate a snapshot from outside the worker.
    val started: Boolean
        get() = service?.stopping == false && endpoint != null && epoch == VpnPlan.epoch.get()

    fun toMap(lease: String?): Map<String, Any?> {
        val started = this.started
        return mapOf(
            "lease" to lease,
            "epoch" to epoch,
            "running" to (service != null),
            "started" to started,
            "vpnActive" to (started && plan != null),
            "controller" to endpoint?.controller,
            "mixedPort" to if (started) endpoint?.mixedPort else null,
            "perAppMode" to plan?.mode,
            "packages" to plan?.packages?.toList(),
            "error" to error,
        )
    }

    companion object {
        @Volatile var current = CoreRuntime()
    }
}
