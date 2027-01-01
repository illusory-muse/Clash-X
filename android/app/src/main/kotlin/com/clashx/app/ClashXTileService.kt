package com.clashx.app

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick Settings tile (fork addition, user-approved). Runs in the :vpn
 * process so it reads the same CoreRuntime snapshot the VPN service
 * publishes. The icon is the current logo's strokes (two diagonal bars
 * and a dot, assets/icon/clash-x-logo.svg) as a monochrome vector; the
 * system tints it by tile state.
 */
class ClashXTileService : TileService() {
    override fun onTileAdded() = refresh()

    override fun onStartListening() = refresh()

    override fun onClick() {
        if (ClashXVpnService.vpnActive()) {
            ClashXVpnService.tileTurnOff(this)
            refresh()
            return
        }
        when (ClashXVpnService.tileTurnOn(this)) {
            ClashXVpnService.TileStart.STARTED -> {
                // Kernel/VPN starts directly without opening the app;
                // the tile state refresh arrives via requestUpdate.
                refresh()
            }
            ClashXVpnService.TileStart.FOREGROUND_BLOCKED -> {
                // Android refused the background FGS start from the tile;
                // a transparent trampoline activity retries under the
                // visible-activity exemption, still without showing UI.
                open(TileStartActivity::class.java)
            }
            ClashXVpnService.TileStart.NEEDS_APP -> {
                // No consent or no saved plan yet: only the app UI can fix that.
                open(MainActivity::class.java)
            }
        }
    }

    private fun open(activity: Class<*>) {
        val intent = Intent(this, activity)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            val pending = PendingIntent.getActivity(
                this, 0, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            startActivityAndCollapse(pending)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun refresh() {
        val tile = qsTile ?: return
        val active = ClashXVpnService.vpnActive()
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "Clash-X"
        if (Build.VERSION.SDK_INT >= 29) {
            tile.subtitle = if (active) "已连接" else "未连接"
        }
        tile.icon = Icon.createWithResource(this, R.drawable.ic_stat_clashx)
        tile.updateTile()
    }

    companion object {
        fun requestUpdate(context: Context) {
            runCatching {
                requestListeningState(
                    context,
                    ComponentName(context, ClashXTileService::class.java),
                )
            }
        }
    }
}
