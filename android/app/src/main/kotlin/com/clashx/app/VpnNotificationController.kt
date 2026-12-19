package com.clashx.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import java.util.Locale

/** Owns the VPN foreground notification and its visible/hidden transitions. */
class VpnNotificationController(private val service: Service) {
    private var shown = false
    private var lastText = ""

    fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = service.getSystemService(NotificationManager::class.java)
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Clash-X VPN",
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.description = "保持 Clash-X 内核运行，显示 VPN 状态与实时网速"
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
    }

    @Synchronized
    fun startConnecting() {
        shown = true
        lastText = ""
        try {
            service.startForeground(
                NOTIFICATION_ID,
                buildNotification("Clash-X 正在连接 VPN…", "正在启用 VPN 接管…"),
            )
        } catch (_: Throwable) {
        }
    }

    @Synchronized
    fun update(vpnOn: Boolean, statusText: String? = null) {
        if (!vpnOn) {
            hide()
            return
        }
        val text = statusText ?: "正在获取网速…"
        if (shown && text == lastText) return
        shown = true
        lastText = text
        try {
            service.getSystemService(NotificationManager::class.java)
                .notify(NOTIFICATION_ID, buildNotification("Clash-X 已连接", text))
        } catch (_: Throwable) {
        }
    }

    @Synchronized
    fun hide() {
        lastText = ""
        if (!shown) return
        shown = false
        try {
            service.stopForeground(Service.STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        try {
            service.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
    }

    private fun buildNotification(title: String, statusText: String): Notification {
        val launch = Intent(service, MainActivity::class.java)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pending = PendingIntent.getActivity(service, 0, launch, flags)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(service, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(service)
        }
        builder
            .setContentTitle(title)
            .setContentText(statusText)
            .setSmallIcon(R.drawable.ic_stat_clashx)
            .setContentIntent(pending)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    companion object {
        private const val CHANNEL_ID = "clashx_vpn"
        private const val NOTIFICATION_ID = 1001

        fun formatSpeed(bytesPerSecond: Long): String {
            val value = bytesPerSecond.coerceAtLeast(0L).toDouble()
            return when {
                value >= 1024 * 1024 -> String.format(Locale.US, "%.1f MB/s", value / (1024 * 1024))
                value >= 1024 -> String.format(Locale.US, "%.1f KB/s", value / 1024)
                else -> "${value.toLong()} B/s"
            }
        }
    }
}
