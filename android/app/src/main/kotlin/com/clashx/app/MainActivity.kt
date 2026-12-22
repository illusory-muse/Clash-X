package com.clashx.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.VpnService
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterActivity() {
    private lateinit var client: RuntimeClient
    private var pendingVpnResult: MethodChannel.Result? = null
    private var pendingConsent: MethodCall? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        client = RuntimeClient(applicationContext)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (isDestroyed || isFinishing) {
                    result.error("session_superseded", "界面已关闭", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "prepareVpn" -> checkConsent(call, result) { prepareVpn(call, result) }
                    "syncCatalog", "repairCatalog", "getCoreConnection", "getVpnState", "startCore", "setVpnEnabled",
                    "refreshRules", "applyConfig", "setMode", "stopVpn" ->
                        client.send(call, result)
                    "getInstalledApps" -> loadInstalledAppsAsync(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            try {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
            } catch (_: Exception) {
            }
        }
    }

    private fun checkConsent(call: MethodCall, result: MethodChannel.Result, granted: () -> Unit) {
        client.send(call, object : MethodChannel.Result by result {
            override fun success(value: Any?) {
                if (value == true && !isDestroyed && !isFinishing) granted()
                else result.error("vpn_changed", "内核或授权状态已更改", null)
            }
        })
    }

    private fun prepareVpn(call: MethodCall, result: MethodChannel.Result) {
        if (pendingVpnResult != null) {
            result.error("vpn_busy", "正在等待上一次 VPN 授权结果", null)
            return
        }
        val intent = try {
            VpnService.prepare(this)
        } catch (_: Exception) {
            result.error("vpn_prepare_failed", "无法检查 VPN 授权", null)
            return
        }
        if (intent == null) {
            requestNotificationPermissionIfNeeded()
            result.success(true)
            return
        }
        pendingVpnResult = result
        pendingConsent = call
        try {
            startActivityForResult(intent, REQUEST_VPN)
        } catch (_: Exception) {
            pendingVpnResult = null
            pendingConsent = null
            result.error("vpn_prepare_failed", "无法打开 VPN 授权页面", null)
        }
    }

    private fun loadInstalledAppsAsync(result: MethodChannel.Result) {
        Thread {
            val apps = getInstalledApps()
            runOnUiThread { result.success(apps) }
        }.start()
    }

    private fun getInstalledApps(): List<Map<String, Any?>> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = packageManager.queryIntentActivities(intent, 0)
        val seen = HashSet<String>()
        val apps = ArrayList<Map<String, Any?>>()
        for (info in resolved) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (!seen.add(pkg)) continue
            val label = try {
                info.loadLabel(packageManager)?.toString()?.ifBlank { pkg } ?: pkg
            } catch (_: Exception) {
                pkg
            }
            val iconBytes = try {
                val drawable = info.loadIcon(packageManager)
                val size = 96
                val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                drawable.setBounds(0, 0, size, size)
                drawable.draw(canvas)
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                bitmap.recycle()
                out.toByteArray()
            } catch (_: Throwable) {
                null
            }
            apps.add(mapOf("name" to label, "packageName" to pkg, "icon" to iconBytes))
        }
        apps.sortBy { (it["name"] as? String)?.lowercase() ?: "" }
        return apps
    }

    override fun onDestroy() {
        pendingVpnResult?.success(false)
        pendingVpnResult = null
        pendingConsent = null
        if (::client.isInitialized) client.close()
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_VPN) {
            val callback = pendingVpnResult
            val call = pendingConsent
            pendingVpnResult = null
            pendingConsent = null
            if (resultCode == RESULT_OK && call != null && callback != null) {
                checkConsent(call, callback) {
                    requestNotificationPermissionIfNeeded()
                    callback.success(true)
                }
            } else callback?.success(false)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    companion object {
        private const val CHANNEL = "com.clashx/native"
        private const val REQUEST_VPN = 0x5601
        private const val REQUEST_NOTIFICATIONS = 0x5602
    }
}
