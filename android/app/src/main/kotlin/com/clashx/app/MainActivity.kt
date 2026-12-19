package com.clashx.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingVpnResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepareVpn" -> prepareVpn(result)
                    "startVpn" -> startVpn(call.arguments as? Map<*, *>, result)
                    "stopVpn" -> {
                        stopService(Intent(this, ClashXVpnService::class.java))
                        result.success(true)
                    }
                    "getVpnState" -> result.success(getVpnState())
                    "getInstalledApps" -> result.success(getInstalledApps())
                    else -> result.notImplemented()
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

    private fun startVpn(args: Map<*, *>?, result: MethodChannel.Result) {
        if (args == null) {
            result.error("bad_args", "缺少启动参数", null)
            return
        }
        val homeDir = args["homeDir"] as? String ?: ""
        val configPath = args["configPath"] as? String ?: ""
        val controller = args["controller"] as? String ?: ""
        val secret = args["secret"] as? String ?: ""
        val perAppMode = args["perAppMode"] as? String ?: "all"
        val packages = (args["packages"] as? List<*>)?.filterIsInstance<String>() ?: emptyList()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            try {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
            } catch (_: Exception) {
            }
        }

        val intent = Intent(this, ClashXVpnService::class.java).apply {
            action = ClashXVpnService.ACTION_START
            putExtra(ClashXVpnService.EXTRA_HOME, homeDir)
            putExtra(ClashXVpnService.EXTRA_CONFIG, configPath)
            putExtra(ClashXVpnService.EXTRA_CONTROLLER, controller)
            putExtra(ClashXVpnService.EXTRA_SECRET, secret)
            putExtra(ClashXVpnService.EXTRA_PER_APP_MODE, perAppMode)
            putStringArrayListExtra(ClashXVpnService.EXTRA_PACKAGES, ArrayList(packages))
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            result.success(true)
        } catch (e: Exception) {
            result.error("vpn_start_failed", e.message ?: "无法启动 VPN 服务", null)
        }
    }

    private fun getVpnState(): Map<String, Any?> = mapOf(
        "running" to CoreRuntime.running,
        "started" to CoreRuntime.startResult,
        "fd" to CoreRuntime.vpnFd,
        "error" to CoreRuntime.lastError,
    )

    private fun getInstalledApps(): List<Map<String, String>> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = packageManager.queryIntentActivities(intent, 0)
        val seen = HashSet<String>()
        val apps = ArrayList<Map<String, String>>()
        for (info in resolved) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (!seen.add(pkg)) continue
            val label = try {
                info.loadLabel(packageManager)?.toString()?.ifBlank { pkg } ?: pkg
            } catch (_: Exception) {
                pkg
            }
            apps.add(mapOf("name" to label, "packageName" to pkg))
        }
        apps.sortBy { it["name"]?.lowercase() ?: "" }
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
