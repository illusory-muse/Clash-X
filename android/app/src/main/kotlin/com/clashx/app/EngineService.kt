package com.clashx.app

import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.Process
import com.clashx.core.NativeCore
import java.io.File
import java.io.FileInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.Executors

/** Bound-only engine process. Inherits protect(fd) for JNI in the same app UID;
 * only ClashXVpnService is registered with Android as the VPN provider. */
class EngineService : VpnService() {
    private val bridge = object : IRuntimeEngine.Stub() {
        override fun start(configPath: String, tun: ParcelFileDescriptor?, controller: String, secret: String): String? =
            synchronized(lock) {
                check(android.os.Binder.getCallingUid() == Process.myUid())
                NativeCore.stop()
                owner = this@EngineService
                val home = File(filesDir, "ClashX/core")
                val fd = tun?.use {
                    check(it.fd > 2)
                    it.detachFd()
                } ?: 0
                NativeCore.start(home.absolutePath, configPath, fd,
                    if (fd != 0) this@EngineService else null, controller, secret)
            }

        override fun reload(configPath: String): String? = synchronized(lock) {
            check(owner === this@EngineService)
            NativeCore.reload(configPath)
        }

        override fun stop() = stopOwned()

        override fun networkChanged() = synchronized(lock) {
            if (owner === this@EngineService) NativeCore.onNetworkChanged()
        }
    }

    override fun onBind(intent: Intent) = bridge

    override fun onDestroy() {
        // Loss of the supervising process also releases the duplicate TUN fd.
        cleanup.execute { stopOwned() }
        super.onDestroy()
    }

    private fun stopOwned() = synchronized(lock) {
        if (owner === this) {
            NativeCore.stop()
            owner = null
        }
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

}
