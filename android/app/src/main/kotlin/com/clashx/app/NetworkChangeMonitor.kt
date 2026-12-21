package com.clashx.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.util.Log

/**
 * Reports meaningful underlying-network changes. Initial callbacks for
 * networks already present at registration and the app's own VPN are ignored.
 */
class NetworkChangeMonitor(context: Context, private val onChanged: () -> Unit) {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val lock = Any()
    private val fingerprints = mutableMapOf<Network, String>()
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var active = false

    fun start() {
        synchronized(lock) {
            if (active) return
            val cm = manager ?: return
            fingerprints.clear()
            for (network in cm.allNetworks) {
                val caps = cm.getNetworkCapabilities(network) ?: continue
                snapshot(cm, network, caps)?.let { fingerprints[network] = it }
            }
            val next = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = changed(network, null)
                override fun onLost(network: Network) {
                    val removed = synchronized(lock) { fingerprints.remove(network) != null }
                    if (removed) notifyChanged()
                }
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
                    changed(network, caps)
                override fun onLinkPropertiesChanged(network: Network, props: LinkProperties) =
                    changed(network, null)
            }
            try {
                val request = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(request, next)
                callback = next
                active = true
            } catch (error: RuntimeException) {
                Log.w(TAG, "无法监听网络变化", error)
            }
        }
    }

    fun stop() {
        synchronized(lock) {
            active = false
            fingerprints.clear()
            val current = callback ?: return
            callback = null
            try {
                manager?.unregisterNetworkCallback(current)
            } catch (_: RuntimeException) {
            }
        }
    }

    private fun changed(network: Network, caps: NetworkCapabilities?) {
        val cm = manager ?: return
        val currentCaps = caps ?: cm.getNetworkCapabilities(network) ?: return
        val value = snapshot(cm, network, currentCaps) ?: return
        val notify = synchronized(lock) {
            if (!active) return
            val previous = fingerprints.put(network, value)
            previous != value
        }
        if (notify) notifyChanged()
    }

    private fun notifyChanged() {
        if (synchronized(lock) { active }) onChanged()
    }

    private fun snapshot(
        cm: ConnectivityManager,
        network: Network,
        caps: NetworkCapabilities,
    ): String? {
        // Changes to the app's own VPN should not recursively refresh Mihomo.
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return null
        val props = cm.getLinkProperties(network)
        return buildString {
            append(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET))
            append('|').append(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
            append('|').append(caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI))
            append('|').append(caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR))
            append('|').append(caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
            append('|').append(props?.interfaceName.orEmpty())
            append('|').append(props?.dnsServers?.joinToString(",") { it.hostAddress.orEmpty() })
            append('|').append(props?.routes?.joinToString(",") { it.toString() })
        }
    }

    companion object {
        private const val TAG = "ClashXNetwork"
    }
}
