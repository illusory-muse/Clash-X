package com.clashx.app

import android.os.SystemClock
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** One monitor per connected VPN. A late sample never updates its replacement. */
internal class VpnTrafficMonitor(
    controller: String,
    private val secret: String,
    private val onSample: (String) -> Unit,
) : AutoCloseable {
    private val endpoint = URL("http://$controller/connections")
    private val executor = Executors.newSingleThreadScheduledExecutor()
    private var lastDown = 0L
    private var lastUp = 0L
    private var lastTime = 0L

    fun start() {
        executor.scheduleWithFixedDelay(::poll, 0, 1000, TimeUnit.MILLISECONDS)
    }

    private fun poll() {
        val data = try {
            fetch() ?: return
        } catch (_: IOException) {
            // The controller may not yet be listening during a service transition.
            return
        } catch (_: org.json.JSONException) {
            return
        }
        val down = data.optLong("downloadTotal", 0L)
        val up = data.optLong("uploadTotal", 0L)
        val active = data.optJSONArray("connections")?.length() ?: 0
        val now = SystemClock.elapsedRealtime()
        val elapsed = (now - lastTime).coerceAtLeast(1L)
        fun speed(delta: Long): String {
            val rate = if (lastTime == 0L) 0L else delta.coerceAtLeast(0L) * 1000 / elapsed
            return VpnNotificationController.formatSpeed(rate)
        }
        val text = "↓ ${speed(down - lastDown)}  ↑ ${speed(up - lastUp)} · $active 个连接"
        lastTime = now
        lastDown = down
        lastUp = up
        onSample(text)
    }

    private fun fetch(): JSONObject? {
        val connection = endpoint.openConnection(Proxy.NO_PROXY) as HttpURLConnection
        return try {
            connection.connectTimeout = 800
            connection.readTimeout = 800
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Authorization", "Bearer $secret")
            if (connection.responseCode != HttpURLConnection.HTTP_OK) return null
            connection.inputStream.bufferedReader().use { JSONObject(it.readText()) }
        } finally {
            connection.disconnect()
        }
    }

    override fun close() {
        executor.shutdownNow()
    }
}
