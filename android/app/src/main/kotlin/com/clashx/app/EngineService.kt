package com.clashx.app

import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import com.clashx.core.NativeCore
import java.io.File
import java.io.FileInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.Executors

/** Bound-only engine process. Inherits protect(fd) for JNI in the same app UID;
 * only ClashXVpnService is registered with Android as the VPN provider. */
class EngineService : VpnService() {
    @Volatile private var destroyed = false

    private fun checkCaller() {
        check(android.os.Binder.getCallingUid() == Process.myUid())
    }

    private val bridge = object : IRuntimeEngine.Stub() {
        override fun start(
            configPath: String, tun: ParcelFileDescriptor?, controller: String, secret: String, deadlineMs: Long,
        ): Int = tun.use {
            checkCaller()
            guarded(deadlineMs) {
                check(!destroyed)
                val home = File(filesDir, "ClashX/core").absolutePath
                if (tun != null) check(tun.fd > 2)
                stopCore()
                owner = this@EngineService
                // Before detach, every exception must release Binder's duplicate.
                // After JNI entry, only Go may close the descriptor, even on failure.
                val fd = tun?.detachFd() ?: 0
                try {
                    NativeCore.startAndGetPort(home, configPath, fd,
                        if (fd != 0) this@EngineService else null, controller, secret)
                } catch (missing: UnsatisfiedLinkError) {
                    if (fd != 0) ParcelFileDescriptor.adoptFd(fd).close()
                    throw missing
                }
            }
        }

        override fun reload(configPath: String, deadlineMs: Long): String? {
            checkCaller()
            return guarded(deadlineMs) {
                check(!destroyed && owner === this@EngineService)
                NativeCore.reload(configPath)
            }
        }

        override fun stop(deadlineMs: Long) {
            checkCaller()
            stopOwned(deadlineMs)
        }

        override fun networkChanged(deadlineMs: Long) {
            checkCaller()
            guarded(deadlineMs) {
                if (!destroyed && owner === this@EngineService) NativeCore.onNetworkChanged()
            }
        }
    }

    override fun onBind(intent: Intent) = bridge

    override fun onDestroy() {
        // Loss of the supervising process also releases the duplicate TUN fd.
        destroyed = true
        cleanup.execute { stopOwned() }
        super.onDestroy()
    }

    private fun <T> guarded(deadlineMs: Long, operation: () -> T): T = synchronized(lock) {
        // Recheck after acquiring ownership. A stale Binder invocation must
        // never reach Go once the supervisor has abandoned its generation.
        EngineDeadline.supervise(deadlineMs - SystemClock.elapsedRealtime(), ::retireProcess, operation)
    }

    private fun stopOwned(deadlineMs: Long? = null) = synchronized(lock) {
        if (owner === this) {
            guarded(deadlineMs ?: (SystemClock.elapsedRealtime() + EngineDeadline.CONTROL_MS)) {
                stopCore()
                owner = null
            }
        }
    }

    private fun stopCore() {
        if (!NativeCore.stop()) retireProcess()
    }

    // Only this private :engine process owns JNI state and the duplicate
    // tunnel descriptor. Never signal a PID cached by a different process.
    private fun retireProcess(): Nothing {
        Process.killProcess(Process.myPid())
        error("内核进程无法安全复用")
    }

    companion object {
        private val lock = Any()
        private val cleanup = Executors.newSingleThreadExecutor()
        private var owner: EngineService? = null
        // fd 0 is the native sentinel for local-only mode.
        private val stdioKeepAlive = List(3) { FileInputStream("/dev/null") }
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

    /** Default underlying network as "interface|gateway" for concord's
     * network.update (link-change detection and Tailscale port mapping). */
    @Suppress("unused")
    fun networkInfo(): String {
        return try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return ""
            // The system default network first (activeNetwork); while our
            // VPN is up that is the VPN itself, so then prefer a validated
            // underlying network over whichever allNetworks lists first.
            val candidates = buildList {
                cm.activeNetwork?.let { add(it) }
                addAll(cm.allNetworks)
            }.distinct()
            var fallback: String? = null
            for (network in candidates) {
                val caps = cm.getNetworkCapabilities(network) ?: continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
                val props = cm.getLinkProperties(network) ?: continue
                val gateway = props.routes.firstOrNull {
                    it.isDefaultRoute && it.gateway is java.net.Inet4Address
                }?.gateway?.hostAddress.orEmpty()
                val info = "${props.interfaceName.orEmpty()}|$gateway"
                if (network == cm.activeNetwork ||
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                ) return info
                if (fallback == null) fallback = info
            }
            fallback.orEmpty()
        } catch (_: Throwable) {
            ""
        }
    }

}
