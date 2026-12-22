package com.clashx.app

import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Stream the same one-second rates as the dashboard without fetching every connection. */
internal class VpnTrafficMonitor(
    controller: String,
    private val secret: String,
    private val onSample: (up: Long, down: Long) -> Unit,
) : AutoCloseable {
    private val endpoint = URL("http://$controller/traffic")
    private val executor = Executors.newSingleThreadScheduledExecutor()
    @Volatile private var closed = false
    @Volatile private var connection: HttpURLConnection? = null

    fun start() {
        executor.scheduleWithFixedDelay(::stream, 0, 1, TimeUnit.SECONDS)
    }

    private fun stream() {
        if (closed) return
        var active: HttpURLConnection? = null
        try {
            active = (endpoint.openConnection(Proxy.NO_PROXY) as HttpURLConnection).also {
                it.connectTimeout = 1000
                it.readTimeout = 4000
                it.instanceFollowRedirects = false
                it.setRequestProperty("Authorization", "Bearer $secret")
                connection = it
            }
            if (closed) return
            if (active.responseCode != HttpURLConnection.HTTP_OK) return
            active.inputStream.bufferedReader().use { reader ->
                while (!closed && !executor.isShutdown) {
                    val line = reader.readLine() ?: break
                    if (closed) break
                    val sample = JSONObject(line)
                    if (closed) break
                    onSample(sample.getLong("up"), sample.getLong("down"))
                }
            }
        } catch (_: IOException) {
            // A controller restart closes the stream. Retry on the next scheduled run.
        } catch (_: JSONException) {
            // A partial sample is not a speed measurement.
        } finally {
            if (connection === active) connection = null
            active?.disconnect()
        }
    }

    override fun close() {
        closed = true
        try {
            connection?.disconnect()
        } catch (_: RuntimeException) {
            // Losing a controller stream must not prevent engine recovery.
        } finally {
            executor.shutdownNow()
        }
    }
}
