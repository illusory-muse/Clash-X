package com.clashx.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import com.clashx.core.NativeCore
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

class ClashXVpnService : VpnService() {
    private var tunPfd: ParcelFileDescriptor? = null
    private val lock = Any()

    @Volatile
    private var stopping = false

    @Volatile
    private var statsExecutor: ScheduledExecutorService? = null

    @Volatile
    private var lastNotifyText = ""

    private var lastDownTotal = 0L
    private var lastUpTotal = 0L
    private var lastStatsAt = 0L

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopVpn()
            return START_NOT_STICKY
        }
        synchronized(lock) {
            if (stopping) return START_NOT_STICKY
        }
        startForeground(NOTIFICATION_ID, buildNotification("正在建立 VPN 连接…"))

        val homeDir = intent?.getStringExtra(EXTRA_HOME) ?: ""
        val configPath = intent?.getStringExtra(EXTRA_CONFIG) ?: ""
        val controller = intent?.getStringExtra(EXTRA_CONTROLLER) ?: ""
        val secret = intent?.getStringExtra(EXTRA_SECRET) ?: ""
        val perAppMode = intent?.getStringExtra(EXTRA_PER_APP_MODE) ?: "all"
        val packages = intent?.getStringArrayListExtra(EXTRA_PACKAGES) ?: arrayListOf()

        CoreRuntime.lastError = null
        CoreRuntime.startResult = false
        CoreRuntime.running = true
        CoreRuntime.vpnFd = 0
        CoreRuntime.controller = controller
        CoreRuntime.secret = secret

        Thread {
            try {
                val builder = Builder()
                    .setSession("Clash-X")
                    .setMtu(9000)
                    .addAddress("172.19.0.1", 30)
                    .addRoute("0.0.0.0", 0)
                    .addDnsServer("172.19.0.2")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    builder.setMetered(false)
                }
                try {
                    builder.setBlocking(false)
                } catch (_: Throwable) {
                }

                if (perAppMode == "whitelist") {
                    try {
                        builder.addAllowedApplication(packageName)
                    } catch (_: Exception) {
                    }
                    for (pkg in packages) {
                        try {
                            builder.addAllowedApplication(pkg)
                        } catch (_: Exception) {
                        }
                    }
                } else if (perAppMode == "blacklist") {
                    for (pkg in packages) {
                        if (pkg == packageName) continue
                        try {
                            builder.addDisallowedApplication(pkg)
                        } catch (_: Exception) {
                        }
                    }
                }

                val pfd = builder.establish()
                    ?: throw IllegalStateException("系统拒绝了 VPN 连接")
                synchronized(lock) {
                    if (stopping) {
                        try {
                            pfd.close()
                        } catch (_: Throwable) {
                        }
                        return@Thread
                    }
                    tunPfd = pfd
                }
                val fd = pfd.detachFd()
                CoreRuntime.vpnFd = fd

                val error = NativeCore.start(
                    homeDir,
                    configPath,
                    fd,
                    this,
                    controller,
                    secret,
                )

                synchronized(lock) {
                    if (stopping) {
                        try {
                            NativeCore.stop()
                        } catch (_: Throwable) {
                        }
                        CoreRuntime.running = false
                        CoreRuntime.vpnFd = 0
                        return@Thread
                    }
                }

                if (error != null) {
                    CoreRuntime.lastError = error
                    CoreRuntime.running = false
                    CoreRuntime.vpnFd = 0
                    try {
                        NativeCore.stop()
                    } catch (_: Throwable) {
                    }
                    stopSelf()
                } else {
                    CoreRuntime.startResult = true
                    startStatsUpdates()
                }
            } catch (t: Throwable) {
                CoreRuntime.lastError = t.message ?: t.toString()
                CoreRuntime.running = false
                CoreRuntime.vpnFd = 0
                stopSelf()
            }
        }.start()

        return START_NOT_STICKY
    }

    private fun startStatsUpdates() {
        statsExecutor?.shutdownNow()
        lastStatsAt = 0L
        lastDownTotal = 0L
        lastUpTotal = 0L
        val executor = Executors.newSingleThreadScheduledExecutor()
        statsExecutor = executor
        executor.scheduleWithFixedDelay(
            { pollTrafficAndRefresh() },
            0L,
            1000L,
            TimeUnit.MILLISECONDS,
        )
    }

    private fun pollTrafficAndRefresh() {
        if (stopping || !CoreRuntime.running || !CoreRuntime.startResult) return
        val controller = CoreRuntime.controller
        if (controller.isEmpty()) return
        var connection: HttpURLConnection? = null
        try {
            connection = (URL("http://$controller/connections").openConnection() as HttpURLConnection).apply {
                connectTimeout = 800
                readTimeout = 800
                requestMethod = "GET"
                setRequestProperty("Accept", "application/json")
                if (CoreRuntime.secret.isNotEmpty()) {
                    setRequestProperty("Authorization", "Bearer ${CoreRuntime.secret}")
                }
            }
            if (connection.responseCode != HttpURLConnection.HTTP_OK) return
            val body = connection.inputStream.bufferedReader().use { it.readText() }
            val json = JSONObject(body)
            val downTotal = json.optLong("downloadTotal", 0L)
            val upTotal = json.optLong("uploadTotal", 0L)
            val active = json.optJSONArray("connections")?.length() ?: 0
            val now = SystemClock.elapsedRealtime()
            var downSpeed = 0L
            var upSpeed = 0L
            if (lastStatsAt > 0L) {
                val seconds = ((now - lastStatsAt).coerceAtLeast(1L)) / 1000.0
                downSpeed = ((downTotal - lastDownTotal).coerceAtLeast(0L) / seconds).toLong()
                upSpeed = ((upTotal - lastUpTotal).coerceAtLeast(0L) / seconds).toLong()
            }
            lastDownTotal = downTotal
            lastUpTotal = upTotal
            lastStatsAt = now
            val text = "↓ ${formatSpeed(downSpeed)}  ↑ ${formatSpeed(upSpeed)} · $active 个连接"
            updateNotification(text)
        } catch (_: Throwable) {
            // The core API may still be warming up; the next tick retries.
        } finally {
            connection?.disconnect()
        }
    }

    private fun formatSpeed(bytesPerSecond: Long): String {
        val value = bytesPerSecond.coerceAtLeast(0L).toDouble()
        return when {
            value >= 1024 * 1024 -> String.format(Locale.US, "%.1f MB/s", value / (1024 * 1024))
            value >= 1024 -> String.format(Locale.US, "%.1f KB/s", value / 1024)
            else -> "${value.toLong()} B/s"
        }
    }

    private fun updateNotification(text: String) {
        if (stopping || text == lastNotifyText) return
        lastNotifyText = text
        val manager = getSystemService(NotificationManager::class.java)
        manager.notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun stopStatsUpdates() {
        try {
            statsExecutor?.shutdownNow()
        } catch (_: Throwable) {
        }
        statsExecutor = null
    }

    private fun stopVpn() {
        stopStatsUpdates()
        synchronized(lock) {
            stopping = true
            try {
                NativeCore.stop()
            } catch (_: Throwable) {
            }
            try {
                tunPfd?.close()
            } catch (_: Throwable) {
            }
            tunPfd = null
        }
        CoreRuntime.running = false
        CoreRuntime.startResult = false
        CoreRuntime.vpnFd = 0
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        try {
            getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
        stopSelf()
    }

    override fun onRevoke() {
        stopVpn()
        super.onRevoke()
    }

    override fun onDestroy() {
        stopStatsUpdates()
        synchronized(lock) {
            stopping = true
            if (CoreRuntime.running) {
                try {
                    NativeCore.stop()
                } catch (_: Throwable) {
                }
            }
            try {
                tunPfd?.close()
            } catch (_: Throwable) {
            }
            tunPfd = null
        }
        CoreRuntime.running = false
        CoreRuntime.startResult = false
        CoreRuntime.vpnFd = 0
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        try {
            getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Clash-X VPN",
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.description = "显示 VPN 连接状态、实时网速与活跃连接数"
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(statusText: String): Notification {
        val launch = Intent(this, MainActivity::class.java)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pending = PendingIntent.getActivity(this, 0, launch, flags)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setContentTitle("Clash-X 已连接")
            .setContentText(statusText)
            .setSmallIcon(R.drawable.ic_stat_clashx)
            .setContentIntent(pending)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    companion object {
        const val ACTION_START = "com.clashx.app.action.START_VPN"
        const val ACTION_STOP = "com.clashx.app.action.STOP_VPN"
        const val EXTRA_HOME = "homeDir"
        const val EXTRA_CONFIG = "configPath"
        const val EXTRA_CONTROLLER = "controller"
        const val EXTRA_SECRET = "secret"
        const val EXTRA_PER_APP_MODE = "perAppMode"
        const val EXTRA_PACKAGES = "packages"
        private const val CHANNEL_ID = "clashx_vpn"
        private const val NOTIFICATION_ID = 1001
    }
}
