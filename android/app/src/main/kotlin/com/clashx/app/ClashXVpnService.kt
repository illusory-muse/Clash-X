package com.clashx.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.clashx.core.NativeCore

class ClashXVpnService : VpnService() {
    private var tunPfd: ParcelFileDescriptor? = null
    private val lock = Any()

    @Volatile
    private var stopping = false

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopVpn()
            return START_NOT_STICKY
        }
        synchronized(lock) {
            if (stopping) return START_NOT_STICKY
        }
        startForeground(NOTIFICATION_ID, buildNotification())

        val homeDir = intent?.getStringExtra(EXTRA_HOME) ?: ""
        val configPath = intent?.getStringExtra(EXTRA_CONFIG) ?: ""
        val controller = intent?.getStringExtra(EXTRA_CONTROLLER) ?: ""
        val secret = intent?.getStringExtra(EXTRA_SECRET) ?: ""
        val perAppMode = intent?.getStringExtra(EXTRA_PER_APP_MODE) ?: "all"
        val packages = intent?.getStringArrayListExtra(EXTRA_PACKAGES) ?: arrayListOf()

        CoreRuntime.lastError = null
        CoreRuntime.startResult = false
        CoreRuntime.running = true
        CoreRuntime.vpnFd = 0
        CoreRuntime.controller = controller
        CoreRuntime.secret = secret

        Thread {
            try {
                val builder = Builder()
                    .setSession("Clash-X")
                    .setMtu(9000)
                    .addAddress("172.19.0.1", 30)
                    .addRoute("0.0.0.0", 0)
                    .addDnsServer("172.19.0.2")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    builder.setMetered(false)
                }
                try {
                    builder.setBlocking(false)
                } catch (_: Throwable) {
                }

                if (perAppMode == "whitelist") {
                    try {
                        builder.addAllowedApplication(packageName)
                    } catch (_: Exception) {
                    }
                    for (pkg in packages) {
                        try {
                            builder.addAllowedApplication(pkg)
                        } catch (_: Exception) {
                        }
                    }
                } else if (perAppMode == "blacklist") {
                    for (pkg in packages) {
                        if (pkg == packageName) continue
                        try {
                            builder.addDisallowedApplication(pkg)
                        } catch (_: Exception) {
                        }
                    }
                }

                val pfd = builder.establish()
                    ?: throw IllegalStateException("系统拒绝了 VPN 连接")
                synchronized(lock) {
                    if (stopping) {
                        try {
                            pfd.close()
                        } catch (_: Throwable) {
                        }
                        return@Thread
                    }
                    tunPfd = pfd
                }
                val fd = pfd.detachFd()
                CoreRuntime.vpnFd = fd

                val error = NativeCore.start(
                    homeDir,
                    configPath,
                    fd,
                    this,
                    controller,
                    secret,
                )

                synchronized(lock) {
                    if (stopping) {
                        try {
                            NativeCore.stop()
                        } catch (_: Throwable) {
                        }
                        CoreRuntime.running = false
                        CoreRuntime.vpnFd = 0
                        return@Thread
                    }
                }

                if (error != null) {
                    CoreRuntime.lastError = error
                    CoreRuntime.running = false
                    CoreRuntime.vpnFd = 0
                    try {
                        NativeCore.stop()
                    } catch (_: Throwable) {
                    }
                    stopSelf()
                } else {
                    CoreRuntime.startResult = true
                }
            } catch (t: Throwable) {
                CoreRuntime.lastError = t.message ?: t.toString()
                CoreRuntime.running = false
                CoreRuntime.vpnFd = 0
                stopSelf()
            }
        }.start()

        return START_NOT_STICKY
    }

    private fun stopVpn() {
        synchronized(lock) {
            stopping = true
            try {
                NativeCore.stop()
            } catch (_: Throwable) {
            }
            try {
                tunPfd?.close()
            } catch (_: Throwable) {
            }
            tunPfd = null
        }
        CoreRuntime.running = false
        CoreRuntime.vpnFd = 0
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        stopSelf()
    }

    override fun onRevoke() {
        stopVpn()
        super.onRevoke()
    }

    override fun onDestroy() {
        synchronized(lock) {
            stopping = true
            if (CoreRuntime.running) {
                try {
                    NativeCore.stop()
                } catch (_: Throwable) {
                }
            }
            try {
                tunPfd?.close()
            } catch (_: Throwable) {
            }
            tunPfd = null
        }
        CoreRuntime.running = false
        CoreRuntime.vpnFd = 0
        super.onDestroy()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Clash-X VPN",
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.description = "保持 Clash-X 代理连接"
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val launch = Intent(this, MainActivity::class.java)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pending = PendingIntent.getActivity(this, 0, launch, flags)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("Clash-X 运行中")
            .setContentText("点击返回应用")
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentIntent(pending)
            .setOngoing(true)
            .build()
    }

    companion object {
        const val ACTION_START = "com.clashx.app.action.START_VPN"
        const val ACTION_STOP = "com.clashx.app.action.STOP_VPN"
        const val EXTRA_HOME = "homeDir"
        const val EXTRA_CONFIG = "configPath"
        const val EXTRA_CONTROLLER = "controller"
        const val EXTRA_SECRET = "secret"
        const val EXTRA_PER_APP_MODE = "perAppMode"
        const val EXTRA_PACKAGES = "packages"
        private const val CHANNEL_ID = "clashx_vpn"
        private const val NOTIFICATION_ID = 1001
    }
}
