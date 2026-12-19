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
                    "startCore" -> startCore(call.arguments as? Map<*, *>, result)
                    "setVpnEnabled" -> setVpnEnabled(call.arguments, result)
                    "startVpn" -> startCore(call.arguments as? Map<*, *>, result)
                    "stopVpn" -> {
                        val intent = Intent(this, ClashXVpnService::class.java).apply {
                            action = ClashXVpnService.ACTION_STOP
                        }
                        startService(intent)
                        result.success(true)
                    }
                    "getVpnState" -> result.success(getVpnState())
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

    private fun serviceIntent(action: String, args: Map<*, *>?): Intent {
        val intent = Intent(this, ClashXVpnService::class.java).apply {
            this.action = action
            if (args != null) {
                if (args.containsKey("homeDir")) putExtra(ClashXVpnService.EXTRA_HOME, args["homeDir"] as? String ?: "")
                if (args.containsKey("configPath")) putExtra(ClashXVpnService.EXTRA_CONFIG, args["configPath"] as? String ?: "")
                if (args.containsKey("controller")) putExtra(ClashXVpnService.EXTRA_CONTROLLER, args["controller"] as? String ?: "")
                if (args.containsKey("secret")) putExtra(ClashXVpnService.EXTRA_SECRET, args["secret"] as? String ?: "")
                if (args.containsKey("perAppMode")) putExtra(ClashXVpnService.EXTRA_PER_APP_MODE, args["perAppMode"] as? String ?: "all")
                if (args.containsKey("packages")) {
                    val packages = (args["packages"] as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                    putStringArrayListExtra(ClashXVpnService.EXTRA_PACKAGES, ArrayList(packages))
                }
            }
        }
        return intent
    }

    private fun dispatchForegroundService(intent: Intent) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun startCore(args: Map<*, *>?, result: MethodChannel.Result) {
        if (args == null) {
            result.error("bad_args", "缺少启动参数", null)
            return
        }
        try {
            // Local-only core daemon: ordinary background service, no
            // foreground notification. Notification is only shown for VPN.
            startService(serviceIntent(ClashXVpnService.ACTION_START_CORE, args))
            result.success(true)
        } catch (e: Exception) {
            result.error("core_start_failed", e.message ?: "无法启动内核服务", null)
        }
    }

    private fun setVpnEnabled(args: Any?, result: MethodChannel.Result) {
        val map = args as? Map<*, *>
        val enabled = map?.get("enabled") as? Boolean ?: false
        if (enabled) requestNotificationPermissionIfNeeded()
        try {
            val action = if (enabled) ClashXVpnService.ACTION_VPN_ON else ClashXVpnService.ACTION_VPN_OFF
            val intent = Intent(this, ClashXVpnService::class.java).apply {
                this.action = action
                if (map != null) {
                    if (map.containsKey("perAppMode")) {
                        putExtra(ClashXVpnService.EXTRA_PER_APP_MODE, map["perAppMode"] as? String ?: "all")
                    }
                    if (map.containsKey("packages")) {
                        val pkgs = (map["packages"] as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                        putStringArrayListExtra(ClashXVpnService.EXTRA_PACKAGES, ArrayList(pkgs))
                    }
                }
            }
            if (enabled) {
                dispatchForegroundService(intent)
            } else {
                // VPN-off keeps the service alive as a normal background service
                // and removes its notification.
                startService(intent)
            }
            result.success(true)
        } catch (e: Exception) {
            result.error("vpn_toggle_failed", e.message ?: "无法切换 VPN 状态", null)
        }
    }

    private fun getVpnState(): Map<String, Any?> = mapOf(
        "running" to CoreRuntime.running,
        "started" to CoreRuntime.startResult,
        "fd" to CoreRuntime.vpnFd,
        "vpnActive" to CoreRuntime.vpnActive,
        "error" to CoreRuntime.lastError,
        "generation" to CoreRuntime.generation,
    )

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
