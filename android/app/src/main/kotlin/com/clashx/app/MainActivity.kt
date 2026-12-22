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
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterActivity() {
    private var pendingVpnResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepareVpn" -> prepareVpn(result)
                    "startCore" -> dispatch(ClashXVpnService.ACTION_START_CORE, call.arguments, result)
                    "setVpnEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled")
                        if (enabled == null) {
                            result.error("bad_args", "缺少 VPN 开关参数", null)
                        } else {
                            if (enabled) requestNotificationPermissionIfNeeded()
                            val action = if (enabled) ClashXVpnService.ACTION_VPN_ON else ClashXVpnService.ACTION_VPN_OFF
                            dispatch(action, call.arguments, result)
                        }
                    }
                    "stopVpn" -> dispatch(ClashXVpnService.ACTION_STOP, call.arguments, result)
                    "getCoreConnection" -> ClashXVpnService.connection(applicationContext) { state ->
                        runOnUiThread { result.success(state) }
                    }
                    "getVpnState" -> result.success(CoreRuntime.current.toMap())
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

    private fun prepareVpn(result: MethodChannel.Result) {
        if (pendingVpnResult != null) {
            result.error("vpn_busy", "正在等待上一次 VPN 授权结果", null)
            return
        }
        val intent = VpnService.prepare(this)
        if (intent == null) {
            result.success(true)
            return
        }
        pendingVpnResult = result
        try {
            startActivityForResult(intent, REQUEST_VPN)
        } catch (e: Exception) {
            pendingVpnResult = null
            result.error("vpn_prepare_failed", e.message ?: "无法打开 VPN 授权页面", null)
        }
    }

    private fun dispatch(action: String, arguments: Any?, result: MethodChannel.Result) {
        val args = arguments as? Map<*, *>
        val intent = Intent(this, ClashXVpnService::class.java).setAction(action)
        intent.putExtra(CoreCommandResult.EXTRA, CoreCommandResult(result))
        val controller = args?.get(ClashXVpnService.EXTRA_CONTROLLER) as? String
        if (args == null || controller.isNullOrEmpty()) {
            result.error("bad_args", "缺少内核控制地址", null)
            return
        }
        intent.putExtra(ClashXVpnService.EXTRA_CONTROLLER, controller)
        if (action == ClashXVpnService.ACTION_START_CORE) {
            val secret = args[ClashXVpnService.EXTRA_SECRET] as? String
            val port = args[ClashXVpnService.EXTRA_MIXED_PORT] as? Int
            if (secret.isNullOrEmpty() || port == null || port !in 1..65535) {
                result.error("bad_args", "无效的内核启动参数", null)
                return
            }
            intent.putExtra(ClashXVpnService.EXTRA_SECRET, secret)
            intent.putExtra(ClashXVpnService.EXTRA_MIXED_PORT, port)
        }
        if (action == ClashXVpnService.ACTION_VPN_ON) {
            val mode = args[ClashXVpnService.EXTRA_PER_APP_MODE] as? String
            val packages = args[ClashXVpnService.EXTRA_PACKAGES] as? List<*>
            if (mode !in listOf("all", "whitelist", "blacklist") || packages == null || packages.any { it !is String }) {
                result.error("bad_args", "无效的分应用代理参数", null)
                return
            }
            intent.putExtra(ClashXVpnService.EXTRA_PER_APP_MODE, mode)
            intent.putStringArrayListExtra(ClashXVpnService.EXTRA_PACKAGES, ArrayList(packages.filterIsInstance<String>()))
        }
        try {
            val component = if (action == ClashXVpnService.ACTION_VPN_ON && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            if (component == null) result.error("core_unavailable", "无法找到内核服务", null)
        } catch (e: Exception) {
            result.error("core_dispatch_failed", e.message ?: "无法启动内核服务", null)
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
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_VPN) {
            val callback = pendingVpnResult
            pendingVpnResult = null
            callback?.success(resultCode == RESULT_OK)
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
