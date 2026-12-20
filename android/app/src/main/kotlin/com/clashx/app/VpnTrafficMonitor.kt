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

    fun start() {
        executor.scheduleWithFixedDelay(::stream, 0, 1, TimeUnit.SECONDS)
    }

    private fun stream() {
        var connection: HttpURLConnection? = null
        try {
            connection = endpoint.openConnection(Proxy.NO_PROXY) as HttpURLConnection
            connection.connectTimeout = 1000
            connection.readTimeout = 4000
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Authorization", "Bearer $secret")
            if (connection.responseCode != HttpURLConnection.HTTP_OK) return
            connection.inputStream.bufferedReader().use { reader ->
                while (!executor.isShutdown) {
                    val sample = JSONObject(reader.readLine() ?: break)
                    onSample(sample.getLong("up"), sample.getLong("down"))
                }
            }
        } catch (_: IOException) {
            // A controller restart closes the stream. Retry on the next scheduled run.
        } catch (_: JSONException) {
            // A partial sample is not a speed measurement.
        } finally {
            connection?.disconnect()
        }
    }

    override fun close() {
        executor.shutdownNow()
    }
}
