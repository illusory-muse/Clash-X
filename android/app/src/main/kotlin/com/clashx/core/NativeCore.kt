package com.clashx.core

import android.net.VpnService

object NativeCore {
    init {
        System.loadLibrary("clashx_core")
    }

    external fun start(
        homeDir: String,
        configPath: String,
        fd: Int,
        vpn: VpnService?,
        controller: String,
        secret: String,
    ): String?

    external fun reload(configPath: String): String?

    external fun stop()

    external fun onNetworkChanged()
}
