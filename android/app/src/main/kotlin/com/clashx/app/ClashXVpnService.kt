package com.clashx.app

import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ResultReceiver
import com.clashx.core.NativeCore
import java.io.File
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

    private val home by lazy { File(filesDir, "ClashX/core") }
    private val config by lazy { File(home, "runtime.yaml") }
    private lateinit var endpoint: CoreEndpoint
    private lateinit var plan: VpnPlan

    override fun onCreate() {
        super.onCreate()
        notifications = VpnNotificationController(this)
        notifications.createChannel()
        networkMonitor = NetworkChangeMonitor(this) { notifyNetworkChanged() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Android starts an Always-on VPN with SERVICE_INTERFACE or an empty intent.
        // A sticky service restart after process death can also have a null intent.
        val action = intent?.action ?: SERVICE_INTERFACE
        val restore = action == SERVICE_INTERFACE
        val startVpn = restore || action == ACTION_VPN_ON
        @Suppress("DEPRECATION")
        val receiver = intent?.getParcelableExtra<ResultReceiver>(CoreCommandResult.EXTRA)
        if (startVpn) {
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
                when {
                    stopping -> "内核服务已停止"
                    restore -> restoreVpn()
                    else -> executeCommand(action, requireNotNull(intent))
                }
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
        return if (startVpn) START_STICKY else START_NOT_STICKY
    }

    private fun restoreVpn(): String? {
        if (CoreRuntime.current.vpnActive) return null
        val saved = VpnPlan.load(this)
        if (saved == null || !config.isFile || prepare(this) != null) {
            notifications.hide()
            return "没有可恢复的 VPN 配置或授权"
        }
        plan = saved
        if (!CoreRuntime.current.running) {
            try {
                endpoint = saved.newEndpoint()
            } catch (e: java.io.IOException) {
                CoreRuntime.current = CoreRuntime(error = "分配本地控制端口失败")
                return CoreRuntime.current.error
            }
        }
        return restart(true)
    }

    private fun executeCommand(action: String, intent: Intent): String? {
        val controller = intent.getStringExtra(EXTRA_CONTROLLER)
        val current = CoreRuntime.current
        if (current.endpoint != null && current.endpoint.controller != controller) {
            return "内核会话已更换，请重新连接"
        }
        when (action) {
            ACTION_STOP -> {
                VpnPlan.disable(this)
                stopNative()
                CoreRuntime.current = CoreRuntime()
                return null
            }
            ACTION_START_CORE -> {
                if (current.vpnActive) return "VPN 正在运行，请重新连接"
                endpoint = CoreEndpoint(
                    requireNotNull(controller),
                    requireNotNull(intent.getStringExtra(EXTRA_SECRET)),
                    intent.getIntExtra(EXTRA_MIXED_PORT, 0),
                )
            }
            ACTION_VPN_ON -> {
                if (current.endpoint == null) return "内核服务已停止"
                plan = VpnPlan(
                    endpoint.mixedPort,
                    requireNotNull(intent.getStringExtra(EXTRA_PER_APP_MODE)),
                    requireNotNull(intent.getStringArrayListExtra(EXTRA_PACKAGES)),
                )
            }
            ACTION_VPN_OFF -> {
                VpnPlan.disable(this)
                if (!current.running) return null
            }
            else -> return "未知内核操作"
        }
        return restart(action == ACTION_VPN_ON)
    }

    private fun restart(useVpn: Boolean): String? {
        CoreRuntime.current = CoreRuntime(running = true)
        try {
            startNative(useVpn)
            if (useVpn) plan.save(this)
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
            home.absolutePath,
            config.absolutePath,
            fd,
            if (useVpn) this else null,
            endpoint.controller,
            endpoint.secret,
        )
        if (!error.isNullOrEmpty()) throw IllegalStateException(error)
        val snapshot = CoreRuntime(running = true, endpoint = endpoint, vpnActive = useVpn)
        CoreRuntime.current = snapshot
        networkMonitor.start()
        if (useVpn) {
            // Re-assert foreground after native success: an earlier queued OFF
            // command may have hidden the notification while this ON waited.
            notifications.startConnecting()
            traffic = VpnTrafficMonitor(endpoint.controller, endpoint.secret) { up, down ->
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
        if (plan.mode == "whitelist") builder.addAllowedApplication(packageName)
        if (plan.mode != "all") {
            for (pkg in plan.packages) {
                if (pkg == packageName) continue
                try {
                    if (plan.mode == "whitelist") {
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
            VpnPlan.disable(this)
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
        internal fun connection(context: android.content.Context, reply: (Map<String, Any?>) -> Unit) {
            operations.execute {
                val endpoint = CoreRuntime.current.endpoint
                reply(mapOf(
                    "controller" to endpoint?.controller,
                    "secret" to endpoint?.secret,
                    "mixedPort" to endpoint?.mixedPort,
                    "requested" to VpnPlan.requested(context),
                ))
            }
        }

        const val EXTRA_MIXED_PORT = "mixedPort"
        const val EXTRA_CONTROLLER = "controller"
        const val EXTRA_SECRET = "secret"
        const val EXTRA_PER_APP_MODE = "perAppMode"
        const val EXTRA_PACKAGES = "packages"
    }
}
