package com.clashx.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import java.util.Locale

/** One foreground notification per VPN session. */
class VpnNotificationController(private val service: Service) {
    private val manager = service.getSystemService(NotificationManager::class.java)
    private var builder: Notification.Builder? = null
    private var lastText: String? = null

    fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "Clash-X VPN", NotificationManager.IMPORTANCE_LOW)
            channel.description = "VPN 运行期间显示实时上传和下载速度"
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
    }

    @Synchronized
    fun startConnecting() {
        val existing = builder
        if (existing != null) {
            // startForegroundService() requires a startForeground() call for
            // every ACTION_VPN_ON, including rule reloads while already active.
            service.startForeground(NOTIFICATION_ID, existing.build())
            return
        }
        val launch = PendingIntent.getActivity(
            service, 0, Intent(service, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(service, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(service).setPriority(Notification.PRIORITY_LOW)
        }
        val initial = speedText(0, 0)
        // Android 13+ may grant permission after startForeground has already returned.
        lastText = if (manager.areNotificationsEnabled()) initial else null
        notification
            .setContentTitle("Clash-X")
            .setContentText(initial)
            .setSmallIcon(R.drawable.ic_stat_clashx)
            .setContentIntent(launch)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            // Hiding the clock alone doesn't keep speed updates from changing the ranking time.
            .setWhen(System.currentTimeMillis())
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            notification.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        service.startForeground(NOTIFICATION_ID, notification.build())
        builder = notification
    }

    @Synchronized
    fun updateSpeed(up: Long, down: Long) {
        val notification = builder ?: return
        try {
            if (!manager.areNotificationsEnabled()) {
                // Android removes blocked notifications; repost even an unchanged idle rate.
                lastText = null
                return
            }
            val text = speedText(up, down)
            if (text == lastText) return
            manager.notify(NOTIFICATION_ID, notification.setContentText(text).build())
            lastText = text
        } catch (_: RuntimeException) {
            // A transient notification-service failure must not cancel the sampling task.
            lastText = null
        }
    }

    @Synchronized
    fun hide() {
        if (builder == null) return
        builder = null
        try {
            service.stopForeground(Service.STOP_FOREGROUND_REMOVE)
        } catch (_: RuntimeException) {
            // Command completion and native teardown must still run.
        }
    }

    companion object {
        private const val CHANNEL_ID = "clashx_vpn"
        private const val NOTIFICATION_ID = 1001

        internal fun speedText(up: Long, down: Long) = "${formatSpeed(up)} ↑  ${formatSpeed(down)} ↓"

        private fun formatSpeed(rate: Long): String = when {
            rate >= 1024 * 1024 -> String.format(Locale.US, "%.1fMB/s", rate / 1048576.0)
            rate >= 1024 -> String.format(Locale.US, "%.1fKB/s", rate / 1024.0)
            else -> "${rate.coerceAtLeast(0L)}B/s"
        }
    }
}
