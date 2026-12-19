package com.clashx.app

object CoreRuntime {
    @Volatile
    var running: Boolean = false

    @Volatile
    var startResult: Boolean = false

    @Volatile
    var vpnFd: Int = 0

    @Volatile
    var vpnActive: Boolean = false

    @Volatile
    var lastError: String? = null

    @Volatile
    var controller: String = ""

    @Volatile
    var secret: String = ""

    /** Incremented after every successful native core (re)start. */
    @Volatile
    var generation: Long = 0L
}
