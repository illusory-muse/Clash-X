package com.clashx.core

import android.net.VpnService

object NativeCore {
    init {
        // The concord (Rust) engine first: libclashx_core links against it.
        System.loadLibrary("concord")
        System.loadLibrary("clashx_core")
    }

    /** Actual mixed port after listener verification, -1 for config rejection, or zero. */
    external fun startAndGetPort(
        homeDir: String,
        configPath: String,
        fd: Int,
        vpn: VpnService?,
        controller: String,
        secret: String,
    ): Int

    external fun reload(configPath: String): String?

    /** False if a stalled probe still owns process-wide native state. */
    external fun stop(): Boolean

    external fun onNetworkChanged()
}
