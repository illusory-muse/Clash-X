package com.clashx.app

import android.content.Context
import android.content.Intent
import android.os.Build
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Only a launch ticket crosses Binder, never YAML, controller secrets, or app lists.
 * The serial worker waits for Android to deliver onStartCommand, not vice versa. */
internal class CoreCommandResult private constructor() {
    private val id = UUID.randomUUID().toString()
    private val ready = CompletableFuture<ClashXVpnService>()

    /** Wait for the service instance begun by [begin]. Worker thread only:
     * onStartCommand is delivered on the main looper. */
    fun await(foreground: Boolean): ClashXVpnService {
        try {
            return ready.get(8, TimeUnit.SECONDS)
        } catch (_: Exception) {
            throw IllegalStateException(if (foreground) "无法启动 VPN 前台服务" else "无法启动内核服务")
        } finally {
            pending.remove(id, this)
        }
    }

    companion object {
        private const val TICKET = "com.clashx.app.LAUNCH"
        // Keyed by ticket id: begin() now runs on tile/activity main
        // threads, so two begins can overlap (tile double-tap, tile tap
        // during attach()'s start). A single slot let the second begin
        // evict the first, whose deliver then missed and await timed
        // out after 8s.
        private val pending = ConcurrentHashMap<String, CoreCommandResult>()

        fun start(context: Context, foreground: Boolean): ClashXVpnService =
            begin(context, foreground).await(foreground)

        /**
         * Issue the start call synchronously, without waiting. The QS tile
         * needs this split: Android 12+ restricts background foreground
         * service starts and a tile click is not on the exemption list
         * (issuetracker 299506164/377528724), so the caller must learn
         * immediately whether startForegroundService was refused, while it
         * can still fall back to a visible activity. Awaiting happens on
         * the serial worker via [await].
         */
        fun begin(context: Context, foreground: Boolean): CoreCommandResult {
            val ticket = CoreCommandResult()
            pending[ticket.id] = ticket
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
                return ticket
            } catch (error: Exception) {
                pending.remove(ticket.id, ticket)
                throw IllegalStateException(
                    if (foreground) "无法启动 VPN 前台服务" else "无法启动内核服务", error)
            }
        }

        fun deliver(intent: Intent, service: ClashXVpnService?): Boolean {
            val ticket = intent.getStringExtra(TICKET)?.let { pending[it] } ?: return false
            return if (service == null) ticket.ready.completeExceptionally(IllegalStateException())
            else ticket.ready.complete(service)
        }
    }
}
