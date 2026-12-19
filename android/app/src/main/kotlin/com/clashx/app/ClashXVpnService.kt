package com.clashx.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import com.clashx.core.NativeCore
import org.json.JSONObject
import java.net.HttpURLConnection
import java.io.FileInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.URL
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * Owns the always-on Mihomo core daemon.
 *
 * The core starts together with the app in local-only mode (no VPN). The
 * master switch toggles VPN takeover inside this same foreground service:
 * the native core is restarted either with a TUN fd (VPN on) or without one
 * (VPN off), while the service and its notification stay alive.
 */
class ClashXVpnService : VpnService() {
    private var tunPfd: ParcelFileDescriptor? = null
    private val lock = Any()
    private val operations = Executors.newSingleThreadExecutor()

    @Volatile
    private var stopping = false

    @Volatile
    private var statsExecutor: ScheduledExecutorService? = null

    @Volatile
    private var notificationShown = false
    private var lastNotifyText = ""

    private var lastDownTotal = 0L
    private var lastUpTotal = 0L
    private var lastStatsAt = 0L

    private var homeDir = ""
    private var configPath = ""
    private var controller = ""
    private var secret = ""
    private var perAppMode = "all"
    private var packages: ArrayList<String> = arrayListOf()
    private val stdioKeepAlive = ArrayList<FileInputStream>()
    private var stdioEnsured = false

    override fun onCreate() {
        super.onCreate()
        ensureStdioOpen()
        createChannel()
    }

    /**
     * Android app processes may start with fd 0/1/2 closed. mihomo/sing-tun
     * uses fd 0 as the "no tun" sentinel, so occupy stdio slots before
     * duplicating a VPN descriptor; otherwise ParcelFileDescriptor.dup() can
     * return fd 0 or 1 and the VPN would be silently disabled.
     */
    private fun ensureStdioOpen() {
        if (stdioEnsured) return
        stdioEnsured = true
        for (i in 0..2) {
            try {
                stdioKeepAlive.add(FileInputStream("/dev/null"))
            } catch (_: Throwable) {
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: return START_NOT_STICKY
        if (action == ACTION_STOP) {
            stopping = true
            hideNotification()
            operations.execute {
                stopStatsUpdates()
                synchronized(lock) {
                    stopNativeLocked()
                    CoreRuntime.running = false
                    CoreRuntime.startResult = false
                    CoreRuntime.vpnActive = false
                    CoreRuntime.vpnFd = 0
                }
                stopSelf()
            }
            return START_NOT_STICKY
        }

        if (intent.hasExtra(EXTRA_HOME)) homeDir = intent.getStringExtra(EXTRA_HOME) ?: ""
        if (intent.hasExtra(EXTRA_CONFIG)) configPath = intent.getStringExtra(EXTRA_CONFIG) ?: ""
        if (intent.hasExtra(EXTRA_CONTROLLER)) controller = intent.getStringExtra(EXTRA_CONTROLLER) ?: ""
        if (intent.hasExtra(EXTRA_SECRET)) secret = intent.getStringExtra(EXTRA_SECRET) ?: ""
        if (intent.hasExtra(EXTRA_PER_APP_MODE)) {
            perAppMode = intent.getStringExtra(EXTRA_PER_APP_MODE) ?: "all"
        }
        if (intent.hasExtra(EXTRA_PACKAGES)) {
            packages = intent.getStringArrayListExtra(EXTRA_PACKAGES) ?: arrayListOf()
        }

        synchronized(lock) {
            if (stopping) return START_NOT_STICKY
        }

        when (action) {
            ACTION_START_CORE -> operations.execute { handleStartCore() }
            ACTION_VPN_ON -> {
                // Foreground + persistent notification only while VPN is active.
                startForeground(
                    NOTIFICATION_ID,
                    buildNotification("Clash-X 正在连接 VPN…", "正在启用 VPN 接管…"),
                )
                notificationShown = true
                lastNotifyText = ""
                operations.execute { handleSwitchVpn(true) }
            }
            ACTION_VPN_OFF -> operations.execute { handleSwitchVpn(false) }
        }
        return START_NOT_STICKY
    }

    private fun handleStartCore() {
        // Always restart with the latest controller/secret/runtime config: the
        // UI process may have been recreated while this foreground service kept
        // the previous native core alive.
        CoreRuntime.controller = controller
        CoreRuntime.secret = secret
        try {
            synchronized(lock) {
                startNativeLocked(useVpn = false)
            }
            CoreRuntime.lastError = null
        } catch (t: Throwable) {
            CoreRuntime.lastError = t.message ?: t.toString()
            synchronized(lock) {
                stopNativeLocked()
            }
            CoreRuntime.running = false
            CoreRuntime.startResult = false
            stopSelf()
            return
        }
        lastNotifyText = ""
        updateNotification()
    }

    private fun handleSwitchVpn(useVpn: Boolean) {
        if (CoreRuntime.vpnActive == useVpn && CoreRuntime.startResult) return
        CoreRuntime.controller = controller
        CoreRuntime.secret = secret
        CoreRuntime.lastError = null
        val failure = try {
            synchronized(lock) {
                startNativeLocked(useVpn = useVpn)
            }
            null
        } catch (t: Throwable) {
            t
        }
        if (failure == null) {
            CoreRuntime.lastError = null
            lastNotifyText = ""
            updateNotification()
            return
        }
        val message = failure.message ?: failure.toString()
        // If enabling VPN failed, roll back to the local-only core so nodes and
        // latency testing stay available.
        if (useVpn) {
            try {
                synchronized(lock) {
                    startNativeLocked(useVpn = false)
                }
                CoreRuntime.lastError = message
                lastNotifyText = ""
                updateNotification()
            } catch (t2: Throwable) {
                CoreRuntime.lastError = message
                CoreRuntime.running = false
                CoreRuntime.startResult = false
                stopSelf()
            }
        } else {
            CoreRuntime.lastError = message
            CoreRuntime.running = false
            CoreRuntime.startResult = false
            stopSelf()
        }
    }

    private fun stopNativeLocked() {
        stopStatsUpdates()
        try {
            NativeCore.stop()
        } catch (_: Throwable) {
        }
        try {
            tunPfd?.close()
        } catch (_: Throwable) {
        }
        tunPfd = null
        CoreRuntime.vpnFd = 0
        CoreRuntime.vpnActive = false
        CoreRuntime.startResult = false
    }

    /** Called from Go via JNI while the VPN TUN is active (CMFA resolver). */
    @Suppress("unused")
    fun resolvePackage(uid: Int): String {
        if (uid <= 0) return ""
        return try {
            packageManager.getPackagesForUid(uid)?.firstOrNull().orEmpty()
        } catch (_: Throwable) {
            ""
        }
    }

    /** Called from Go via JNI while the VPN TUN is active (CMFA resolver). */
    @Suppress("unused")
    fun resolveUid(protocol: Int, sourceIp: String, sourcePort: Int, targetIp: String, targetPort: Int): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return -1
        if (sourceIp.isBlank() || targetIp.isBlank()) return -1
        return try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return -1
            val source = InetSocketAddress(InetAddress.getByName(sourceIp), sourcePort)
            val target = InetSocketAddress(InetAddress.getByName(targetIp), targetPort)
            cm.getConnectionOwnerUid(protocol, source, target)
        } catch (_: Throwable) {
            -1
        }
    }

    /** Underlying (non-VPN) system DNS servers for mihomo's `system` resolver. */
    @Suppress("unused")
    fun systemDns(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return ""
        return try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return ""
            val servers = LinkedHashSet<String>()
            for (network in cm.allNetworks) {
                val caps = cm.getNetworkCapabilities(network) ?: continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
                val props = cm.getLinkProperties(network) ?: continue
                for (addr in props.dnsServers) {
                    val host = addr.hostAddress ?: continue
                    if (host.isBlank() || host == "::1" || host.startsWith("127.")) continue
                    servers.add(host)
                }
            }
            servers.joinToString(",")
        } catch (_: Throwable) {
            ""
        }
    }

    private fun startNativeLocked(useVpn: Boolean) {
        stopNativeLocked()
        CoreRuntime.running = true
        CoreRuntime.startResult = false
        CoreRuntime.lastError = null
        var fd = 0
        if (useVpn) {
            ensureStdioOpen()
            val builder = Builder()
                .setSession("Clash-X")
                .setMtu(9000)
                // Must match mihomo/sing-tun's derived inet4-address
                // (dns.fake-ip-range 198.18.0.1/16 -> 198.18.0.1/30) and the
                // DNS server address inside that subnet. A mismatched TUN
                // subnet makes the stack drop packets / DNS replies.
                .addAddress("198.18.0.1", 30)
                .addRoute("0.0.0.0", 0)
                .addDnsServer("198.18.0.2")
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
            val pfd = builder.establish() ?: throw IllegalStateException("系统拒绝了 VPN 连接")
            // Standard VpnService handoff: detach the TUN fd and pass ownership
            // to the native core. The core/sing-tun closes it on stop or on any
            // start failure, which tears down the system VPN interface.
            fd = pfd.detachFd()
            tunPfd = null
            if (fd <= 2) {
                try {
                    ParcelFileDescriptor.adoptFd(fd).close()
                } catch (_: Throwable) {
                }
                throw IllegalStateException("VPN 文件描述符分配异常: fd=$fd")
            }
        }
        CoreRuntime.vpnFd = fd
        CoreRuntime.vpnActive = useVpn
        val error = NativeCore.start(
            homeDir,
            configPath,
            fd,
            if (useVpn) this else null,
            controller,
            secret,
        )
        if (!error.isNullOrEmpty()) {
            try {
                tunPfd?.close()
            } catch (_: Throwable) {
            }
            tunPfd = null
            CoreRuntime.vpnFd = 0
            CoreRuntime.vpnActive = false
            throw IllegalStateException(error)
        }
        CoreRuntime.startResult = true
        CoreRuntime.generation += 1L
        startStatsUpdates()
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
        if (!CoreRuntime.vpnActive) return
        val ctrl = CoreRuntime.controller
        if (ctrl.isEmpty()) return
        var connection: HttpURLConnection? = null
        try {
            connection = (URL("http://$ctrl/connections").openConnection() as HttpURLConnection).apply {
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

    private fun hideNotification() {
        lastNotifyText = ""
        if (!notificationShown) return
        notificationShown = false
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        try {
            getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
    }

    private fun updateNotification(statusText: String? = null) {
        if (stopping) return
        val vpnOn = CoreRuntime.vpnActive && CoreRuntime.running && CoreRuntime.startResult
        if (!vpnOn) {
            // No persistent notification when VPN is off (local-only core).
            hideNotification()
            return
        }
        val text = statusText ?: "正在获取网速…"
        if (notificationShown && text == lastNotifyText) return
        notificationShown = true
        lastNotifyText = text
        try {
            getSystemService(NotificationManager::class.java).notify(
                NOTIFICATION_ID,
                buildNotification("Clash-X 已连接", text),
            )
        } catch (_: Throwable) {
        }
    }

    private fun stopStatsUpdates() {
        try {
            statsExecutor?.shutdownNow()
        } catch (_: Throwable) {
        }
        statsExecutor = null
    }

    override fun onRevoke() {
        operations.execute { handleSwitchVpn(false) }
    }

    override fun onDestroy() {
        stopping = true
        try {
            operations.shutdownNow()
        } catch (_: Throwable) {
        }
        stopStatsUpdates()
        synchronized(lock) {
            stopNativeLocked()
        }
        CoreRuntime.running = false
        CoreRuntime.startResult = false
        CoreRuntime.vpnActive = false
        CoreRuntime.vpnFd = 0
        hideNotification()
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
            channel.description = "保持 Clash-X 内核运行，显示 VPN 状态与实时网速"
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(title: String, statusText: String): Notification {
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
            .setContentTitle(title)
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
        const val ACTION_START = "com.clashx.app.action.START_CORE"
        const val ACTION_START_CORE = "com.clashx.app.action.START_CORE"
        const val ACTION_VPN_ON = "com.clashx.app.action.VPN_ON"
        const val ACTION_VPN_OFF = "com.clashx.app.action.VPN_OFF"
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
