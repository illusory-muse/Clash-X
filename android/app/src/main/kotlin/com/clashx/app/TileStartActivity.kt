package com.clashx.app

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Transparent trampoline for the QS tile when Android refuses a background
 * foreground-service start from the tile itself (Android 14/15, see
 * ClashXVpnService.tileTurnOn). A visible activity is on the FGS exemption
 * list, so re-issuing the tile start from here succeeds; the activity
 * finishes immediately and never shows UI. Only if the app UI is genuinely
 * needed (no consent / no saved plan) does it forward to MainActivity.
 */
class TileStartActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        when (ClashXVpnService.tileTurnOn(this)) {
            ClashXVpnService.TileStart.STARTED -> Unit
            ClashXVpnService.TileStart.NEEDS_APP,
            ClashXVpnService.TileStart.FOREGROUND_BLOCKED ->
                startActivity(Intent(this, MainActivity::class.java))
        }
        finish()
    }
}
