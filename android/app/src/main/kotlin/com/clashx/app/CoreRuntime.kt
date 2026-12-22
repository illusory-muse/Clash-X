package com.clashx.app

/** The controller credential stays in process memory and is only sent on an explicit attach. */
internal class CoreEndpoint(val controller: String, val secret: String, val mixedPort: Int)

internal class CoreRuntime(
    val running: Boolean = false,
    val endpoint: CoreEndpoint? = null,
    val vpnActive: Boolean = false,
    val error: String? = null,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "running" to running,
        "started" to (endpoint != null),
        "vpnActive" to vpnActive,
        "controller" to endpoint?.controller,
        "error" to error,
    )

    companion object {
        @Volatile
        var current = CoreRuntime()
    }
}
