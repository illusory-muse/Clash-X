package com.clashx.app

import android.content.Context
import android.content.Intent
import android.os.Build
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Only a launch ticket crosses Binder, never YAML, controller secrets, or app lists.
 * The serial worker waits for Android to deliver onStartCommand, not vice versa. */
internal class CoreCommandResult private constructor() {
    private val id = UUID.randomUUID().toString()
    private val ready = CompletableFuture<ClashXVpnService>()

    companion object {
        private const val TICKET = "com.clashx.app.LAUNCH"
        @Volatile private var pending: CoreCommandResult? = null

        fun start(context: Context, foreground: Boolean): ClashXVpnService {
            val ticket = CoreCommandResult()
            pending = ticket
            try {
                val intent = Intent(context, ClashXVpnService::class.java)
                    .setAction(if (foreground) ClashXVpnService.ACTION_VPN_ON else ClashXVpnService.ACTION_START_CORE)
                    .putExtra(TICKET, ticket.id)
                val component = if (foreground && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                checkNotNull(component)
                return ticket.ready.get(8, TimeUnit.SECONDS)
            } catch (_: Exception) {
                throw IllegalStateException(if (foreground) "无法启动 VPN 前台服务" else "无法启动内核服务")
            } finally {
                pending = null
            }
        }

        fun deliver(intent: Intent, service: ClashXVpnService?): Boolean {
            val ticket = pending ?: return false
            if (intent.getStringExtra(TICKET) != ticket.id) return false
            return if (service == null) ticket.ready.completeExceptionally(IllegalStateException())
            else ticket.ready.complete(service)
        }
    }
}
