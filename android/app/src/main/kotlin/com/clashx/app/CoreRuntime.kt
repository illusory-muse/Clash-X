package com.clashx.app

/** Publish a whole native state at once; a VPN transition error belongs to its caller. */
internal data class CoreRuntime(
    val running: Boolean = false,
    val started: Boolean = false,
    val vpnActive: Boolean = false,
    val error: String? = null,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "running" to running,
        "started" to started,
        "vpnActive" to vpnActive,
        "error" to error,
    )

    companion object {
        @Volatile
        var current = CoreRuntime()
    }
}
