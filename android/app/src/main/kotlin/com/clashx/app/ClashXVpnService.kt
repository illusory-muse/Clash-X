package com.clashx.app

import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ResultReceiver
import com.clashx.core.NativeCore
import java.io.FileInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** The same service runs a local core or a foreground VPN, never both. */
class ClashXVpnService : VpnService() {
    @Volatile
    private var stopping = false

    private var traffic: VpnTrafficMonitor? = null
    private val networkRefreshQueued = AtomicBoolean(false)
    private lateinit var notifications: VpnNotificationController
    private lateinit var networkMonitor: NetworkChangeMonitor

    private var homeDir = ""
    private var configPath = ""
    private var controller = ""
    private var secret = ""
    private var perAppMode = "all"
    private var packages: ArrayList<String> = arrayListOf()

    override fun onCreate() {
        super.onCreate()
        notifications = VpnNotificationController(this)
        notifications.createChannel()
        networkMonitor = NetworkChangeMonitor(this) { notifyNetworkChanged() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: return START_NOT_STICKY
        @Suppress("DEPRECATION")
        val receiver = intent.getParcelableExtra<ResultReceiver>(CoreCommandResult.EXTRA)
        if (action == ACTION_VPN_ON) {
            try {
                notifications.startConnecting()
            } catch (e: RuntimeException) {
                CoreCommandResult.complete(receiver, "无法启动 VPN 前台服务：${e.message}")
                // A failed startForeground must clear this FGS launch timeout.
                stopSelf(startId)
                return START_NOT_STICKY
            }
        }
        operations.execute {
            val error = try {
                if (stopping) "内核服务已停止" else executeCommand(action, intent)
            } catch (failure: LinkageError) {
                val message = "加载原生内核失败：${failure.message}"
                CoreRuntime.current = CoreRuntime(error = message)
                message
            }
            if (!stopping && !CoreRuntime.current.running) {
                notifications.hide()
                stopSelf(startId)
            }
            CoreCommandResult.complete(receiver, error)
        }
        return START_NOT_STICKY
    }

    private fun executeCommand(action: String, intent: Intent): String? {
        when (action) {
            ACTION_STOP -> {
                stopNative()
                CoreRuntime.current = CoreRuntime()
                return null
            }
            ACTION_START_CORE -> {
                homeDir = intent.getStringExtra(EXTRA_HOME).orEmpty()
                configPath = intent.getStringExtra(EXTRA_CONFIG).orEmpty()
                controller = intent.getStringExtra(EXTRA_CONTROLLER).orEmpty()
                secret = intent.getStringExtra(EXTRA_SECRET).orEmpty()
            }
            ACTION_VPN_ON -> {
                perAppMode = intent.getStringExtra(EXTRA_PER_APP_MODE) ?: "all"
                packages = intent.getStringArrayListExtra(EXTRA_PACKAGES) ?: arrayListOf()
            }
            ACTION_VPN_OFF -> Unit
            else -> return "未知内核操作"
        }
        return restart(action == ACTION_VPN_ON)
    }

    private fun restart(useVpn: Boolean): String? {
        CoreRuntime.current = CoreRuntime(running = true)
        try {
            startNative(useVpn)
            return null
        } catch (failure: Exception) {
            var message = failure.message ?: failure.toString()
            if (useVpn) {
                try {
                    // Report the VPN error to this command only. The replacement
                    // local core must remain healthy on subsequent status polls.
                    startNative(false)
                    return message
                } catch (rollback: Exception) {
                    message += "；恢复本地内核失败：${rollback.message}"
                }
            }
            stopNative()
            CoreRuntime.current = CoreRuntime(error = message)
            return message
        } finally {
            if (!stopping && !CoreRuntime.current.vpnActive) notifications.hide()
        }
    }

    private fun stopNative() {
        networkMonitor.stop()
        traffic?.close()
        traffic = null
        NativeCore.stop()
    }

    private fun notifyNetworkChanged() {
        if (stopping || !CoreRuntime.current.running) return
        if (!networkRefreshQueued.compareAndSet(false, true)) return
        operations.execute {
            networkRefreshQueued.set(false)
            if (!stopping && CoreRuntime.current.running) {
                NativeCore.onNetworkChanged()
            }
        }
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

    private fun startNative(useVpn: Boolean) {
        stopNative()
        val fd = if (useVpn) establishTunnel() else 0
        val error = NativeCore.start(
            homeDir,
            configPath,
            fd,
            if (useVpn) this else null,
            controller,
            secret,
        )
        if (!error.isNullOrEmpty()) throw IllegalStateException(error)
        val snapshot = CoreRuntime(running = true, started = true, vpnActive = useVpn)
        CoreRuntime.current = snapshot
        networkMonitor.start()
        if (useVpn) {
            // Re-assert foreground after native success: an earlier queued OFF
            // command may have hidden the notification while this ON waited.
            notifications.startConnecting()
            traffic = VpnTrafficMonitor(controller, secret) { up, down ->
                if (!stopping && CoreRuntime.current === snapshot) notifications.updateSpeed(up, down)
            }.also { it.start() }
        }
    }

    private fun establishTunnel(): Int {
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
        builder.setBlocking(false)
        if (perAppMode == "whitelist") builder.addAllowedApplication(packageName)
        if (perAppMode != "all") {
            for (pkg in packages) {
                if (pkg == packageName) continue
                try {
                    if (perAppMode == "whitelist") {
                        builder.addAllowedApplication(pkg)
                    } else {
                        builder.addDisallowedApplication(pkg)
                    }
                } catch (_: PackageManager.NameNotFoundException) {
                    // The selected app may have been uninstalled since the last launch.
                }
            }
        }
        val tunnel = builder.establish() ?: throw IllegalStateException("系统拒绝了 VPN 连接")
        return tunnel.use {
            check(it.fd > 2) { "VPN 文件描述符分配异常: fd=${it.fd}" }
            it.detachFd()
        }
    }

    override fun onRevoke() {
        operations.execute {
            if (!stopping && CoreRuntime.current.vpnActive) restart(false)
        }
    }

    override fun onDestroy() {
        stopping = true
        notifications.hide()
        // Native startup may still be parsing providers. Queue teardown ahead
        // of the next service's commands without blocking Android's main thread.
        operations.execute {
            if (CoreRuntime.current.running) {
                stopNative()
                CoreRuntime.current = CoreRuntime()
            }
        }
        super.onDestroy()
    }

    companion object {
        private val operations = Executors.newSingleThreadExecutor()

        // Keep descriptors 0/1/2 occupied for the lifetime of this process.
        // sing-tun uses 0 as the sentinel for a missing VPN descriptor.
        private val stdioKeepAlive = List(3) { FileInputStream("/dev/null") }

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
    }
}
