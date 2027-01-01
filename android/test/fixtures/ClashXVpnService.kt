package com.clashx.app

/** Host-only stand-in: CoreCommandResult only needs the type and actions. */
class ClashXVpnService {
    companion object {
        const val ACTION_START_CORE = "com.clashx.app.action.START_CORE"
        const val ACTION_VPN_ON = "com.clashx.app.action.VPN_ON"
    }
}
