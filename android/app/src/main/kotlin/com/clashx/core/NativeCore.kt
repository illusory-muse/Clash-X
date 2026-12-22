package com.clashx.core

import android.net.VpnService

object NativeCore {
    init {
        System.loadLibrary("clashx_core")
    }

    /** Actual mixed port after listener verification, or zero on failure. */
    external fun startAndGetPort(
        homeDir: String,
        configPath: String,
        fd: Int,
        vpn: VpnService?,
        controller: String,
        secret: String,
    ): Int

    external fun reload(configPath: String): String?

    external fun stop()

    external fun onNetworkChanged()
}
