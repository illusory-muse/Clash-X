package com.clashx.app

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.system.Os
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** One serial owner for native start/stop, files, applied routing policy and UI leases. */
class ClashXVpnService : VpnService() {
    internal enum class TileStart { STARTED, NEEDS_APP, FOREGROUND_BLOCKED }
    @Volatile internal var stopping = false
        private set
    private var traffic: VpnTrafficMonitor? = null
    private var tunnel: ParcelFileDescriptor? = null
    private var engine: EngineBinding? = null
    private val retry = Handler(Looper.getMainLooper())
    private val networkRefreshQueued = AtomicBoolean(false)
    private lateinit var notifications: VpnNotificationController
    private lateinit var networkMonitor: NetworkChangeMonitor
    private val home by lazy { File(filesDir, "ClashX/core") }
    private val publication by lazy { ProfilePublication(this) }
    private lateinit var config: File
    private lateinit var endpoint: CoreEndpoint

    override fun onCreate() {
        super.onCreate()
        notifications = VpnNotificationController(this)
        notifications.createChannel()
        networkMonitor = NetworkChangeMonitor(this) { notifyNetworkChanged() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Sticky process restart, Always-on and empty system intents all use
        // the last committed policy. A Flutter launch only carries a ticket.
        val action = intent?.action ?: SERVICE_INTERFACE
        val restore = action == SERVICE_INTERFACE
        val foreground = restore || action == ACTION_VPN_ON
        if (foreground) {
            try {
                notifications.startConnecting()
            } catch (_: RuntimeException) {
                if (intent != null) CoreCommandResult.deliver(intent, null)
                stopSelf(startId)
                return START_NOT_STICKY
            }
        }
        if (!restore && intent != null && CoreCommandResult.deliver(intent, this)) {
            return if (foreground) START_STICKY else START_NOT_STICKY
        }
        val epoch = VpnPlan.epoch.get()
        operations.execute {
            try {
                if (restore && !stopping && epoch == VpnPlan.epoch.get() && CoreRuntime.current.plan == null) {
                    val plan = automaticPlan(this)
                    if (plan != null) restore(plan, epoch)
                }
            } catch (error: Exception) {
                warn((error as? Failure)?.message ?: "恢复 VPN 失败")
            } catch (_: LinkageError) {
                warn("加载原生内核失败")
            } finally {
                settle(startId)
            }
        }
        return if (foreground) START_STICKY else START_NOT_STICKY
    }

    private fun settle(startId: Int? = null) {
        ClashXTileService.requestUpdate(this)
        if (stopping) return
        val state = CoreRuntime.current
        if (state.service !== this || state.plan == null) notifications.hide()
        if (state.service !== this) {
            if (startId == null) stopSelf() else stopSelf(startId)
        }
    }

    private fun configName(): String? = if (::config.isInitialized) config.name else null

    private fun warn(message: String) {
        val state = CoreRuntime.current
        if (state.service == null || state.service === this) {
            CoreRuntime.current = CoreRuntime(state.service, state.endpoint, state.plan, message, state.epoch)
        }
    }

    private fun requireCurrent(epoch: Long) {
        if (stopping || epoch != VpnPlan.epoch.get()) throw Failure("内核或 VPN 授权状态已更改")
    }

    private fun restore(plan: VpnPlan, epoch: Long, persist: Boolean = false) {
        requireCurrent(epoch)
        if (prepare(this) != null) {
            turnOff(disable(this), stop = false)
            throw Failure("VPN 授权已撤销")
        }
        publication.recover()
        val saved = File(home, plan.file)
        if (!saved.isFile) throw Failure("无法读取已保存的 VPN 配置")
        if (CoreRuntime.current.endpoint == null) {
            endpoint = CoreEndpoint.forRecovery()
            config = saved
        } else if (config != saved) {
            throw Failure("本地配置与 VPN 恢复配置不同")
        }
        // A process restart during recovery is another attempt. A normal
        // Always-on launch with no interrupted recovery costs no retries.
        if (plan.interrupted(this)) reserveRetry(plan, epoch)
        transition(plan, epoch, persist = persist)
    }

    // A temporary local fallback must not publish a different YAML over the
    // snapshot still referenced by Android's Always-on recovery intent.
    private fun writableConfig(): File {
        val saved = VpnPlan.load(this)
        if (CoreRuntime.current.plan != null || saved == null) {
            return if (::config.isInitialized) config else File(home, VpnPlan.PRIMARY)
        }
        return File(home, if (saved.file == VpnPlan.PRIMARY) VpnPlan.ALTERNATE else VpnPlan.PRIMARY)
    }

    private inline fun stage(yaml: String, header: String, apply: (File) -> Unit) {
        home.mkdirs()
        val candidate = File.createTempFile(".runtime-", ".tmp", home)
        try {
            candidate.outputStream().use {
                it.write(header.toByteArray())
                it.write(yaml.toByteArray())
                it.fd.sync()
            }
            apply(candidate)
        } finally {
            candidate.delete()
        }
    }

    private fun publish(candidate: File, target: File) {
        Os.rename(candidate.absolutePath, target.absolutePath)
        config = target
    }

    // The service, never a YAML field, supplies the origin. Keep it in the same
    // atomic snapshot so mode edits, rollback and unattended restarts retain it.
    private fun MethodCall.originHeader() = if (requireNotNull(argument<Boolean>("localProfile"))) LOCAL else SUBSCRIPTION

    private fun startLocal(call: MethodCall, epoch: Long) {
        requireCurrent(epoch)
        endpoint = CoreEndpoint(call.argument<String>("controller")!!, call.argument<String>("secret")!!)
        val target = writableConfig()
        val warning = CoreRuntime.current.error
        stage(requireNotNull(call.argument<String>("yaml")), call.originHeader()) { candidate ->
            CoreRuntime.current = CoreRuntime(this, epoch = epoch)
            try {
                startNative(null, candidate, epoch)
                requireCurrent(epoch)
                publish(candidate, target)
                CoreRuntime.current = CoreRuntime(this, endpoint, error = warning, epoch = epoch)
            } catch (failure: Exception) {
                stopNative()
                CoreRuntime.current = CoreRuntime(error = "启动本地内核失败")
                throw failure
            }
        }
    }

    /** Hot changes never replace the tunnel or apply Flutter's next profile
     * during a mode-only update. Go rolls a rejected live reload back itself. */
    private fun mutate(call: MethodCall, epoch: Long) {
        val previous = config.readText()
        val mode = if (call.method == "setMode") call.argument<String>("mode")!! else null
        // encodeRuntimeYaml emits exactly one unindented, plain mode scalar.
        val field = if (mode != null) MODE.findAll(previous).singleOrNull()
            ?: throw Failure("运行时配置缺少有效的模式") else null
        val header = if (mode == null) call.originHeader() else ""
        val next = if (field == null) requireNotNull(call.argument<String>("yaml"))
            else previous.replaceRange(field.groups[1]!!.range, mode!!)
        val unchanged = previous.length == header.length + next.length &&
            previous.startsWith(header) && previous.startsWith(next, header.length)
        if (mode != null && unchanged) return
        val target = writableConfig()
        stage(next, header) { candidate ->
            requireCurrent(epoch)
            // A mode change can lengthen a full-sized snapshot without going
            // through the native parser. Never publish an unreadable recovery file.
            if (mode != null) {
                val prefix = when {
                    previous.startsWith(LOCAL) -> LOCAL.length
                    previous.startsWith(SUBSCRIPTION) -> SUBSCRIPTION.length
                    else -> throw Failure("运行时配置缺少来源标记")
                }
                if (candidate.length() - prefix > MAX_YAML_BYTES) throw Failure("运行时配置过大")
            }
            val plan = CoreRuntime.current.plan
            if (mode == null && plan != null && runtimeIpv6Enabled(previous) != runtimeIpv6Enabled(next)) {
                restartForConfig(call, epoch, plan, candidate, target)
                return@stage
            }
            val result = commitRuntime(
                apply = {
                    when {
                        mode != null -> {
                            endpoint.setMode(mode)
                            RuntimeChange.APPLIED
                        }
                        unchanged -> RuntimeChange.UNCHANGED
                        else -> engine!!.reload(candidate)
                    }
                },
                publish = {
                    requireCurrent(epoch)
                    if (mode != null) publish(candidate, target) else {
                        publication.publish(requireNotNull(call.argument<String>("catalogPath")), candidate, target)
                        config = target
                    }
                },
                recoverCatalog = { if (mode == null) publication.recover() },
                restoreEngine = {
                    if (field != null) endpoint.setMode(field.groupValues[1])
                    else check(engine!!.reload(config) == RuntimeChange.APPLIED)
                },
            )
            when (result) {
                RuntimeResult.Published -> Unit
                RuntimeResult.Rejected -> throw Failure("配置重载失败，未应用")
                RuntimeResult.Unconfirmed -> {
                    invalidateEngine(CoreRuntime.current, ROLLBACK_FAILED)
                    throw Failure(ROLLBACK_FAILED)
                }
                is RuntimeResult.Restored -> {
                    val detail = when (val cause = result.cause) {
                        is android.system.ErrnoException -> "系统错误 ${cause.errno}"
                        is IllegalArgumentException -> "暂存文件无效"
                        else -> "存储空间或权限错误"
                    }
                    throw Failure(if (mode != null) "切换模式失败" else "保存运行时配置失败：$detail")
                }
            }
        }
    }

    /** VpnService addresses/routes/DNS are fixed at establish(); restart only
     * when the new runtime changes the outer IPv6 interface policy. */
    private fun restartForConfig(
        call: MethodCall,
        epoch: Long,
        plan: VpnPlan,
        candidate: File,
        target: File,
    ) {
        val catalogPath = requireNotNull(call.argument<String>("catalogPath"))
        val previousConfig = config
        CoreRuntime.current = CoreRuntime(this, epoch = epoch)
        val result = commitRuntime(
            apply = {
                startNative(plan, candidate, epoch)
                RuntimeChange.APPLIED
            },
            publish = {
                requireCurrent(epoch)
                publication.publish(catalogPath, candidate, target)
                config = target
            },
            recoverCatalog = { publication.recover() },
            restoreEngine = {
                startNative(plan, previousConfig, epoch)
                requireCurrent(epoch)
                CoreRuntime.current = CoreRuntime(this, endpoint, plan, epoch = epoch)
            },
        )
        when (result) {
            RuntimeResult.Published -> {
                CoreRuntime.current = CoreRuntime(this, endpoint, plan, epoch = epoch)
            }
            is RuntimeResult.Restored -> {
                val cause = result.cause
                throw when (cause) {
                    is Failure -> Failure(
                        "切换 VPN IPv6 设置失败：${cause.message ?: "未知错误"}",
                        cause.code,
                    )
                    is android.system.ErrnoException ->
                        Failure("切换 VPN IPv6 设置失败：系统错误 ${cause.errno}")
                    is IllegalArgumentException ->
                        Failure("切换 VPN IPv6 设置失败：暂存文件无效")
                    else -> Failure("切换 VPN IPv6 设置失败：存储空间或权限错误")
                }
            }
            RuntimeResult.Rejected ->
                throw Failure("切换 VPN IPv6 设置失败")
            RuntimeResult.Unconfirmed -> {
                val reason = "VPN IPv6 设置切换失败，恢复原 VPN 失败"
                if (!stopping && epoch == VpnPlan.epoch.get()) {
                    try {
                        fallback(reason, epoch)
                    } catch (_: Exception) {
                        // Surface the original failure below.
                    }
                } else {
                    CoreRuntime.current = CoreRuntime(this, epoch = epoch)
                }
                throw Failure(reason)
            }
        }
    }

    private fun switchPlan(call: MethodCall, epoch: Long) {
        val previous = CoreRuntime.current.plan
        if (call.method == "refreshRules" && previous == null) throw Failure("VPN 已关闭，未更新分应用代理")
        val mode = requireNotNull(call.argument<String>("perAppMode"))
        val packages = requireNotNull(call.argument<List<String>>("packages")).toSet()
        val plan = VpnPlan(mode, packages, config.name)
        if (previous != null && previous.mode == mode && previous.packages == packages) return
        if (prepare(this) != null) {
            turnOff(disable(this), stop = false)
            throw Failure("VPN 授权已撤销")
        }
        transition(plan, epoch, persist = true)
    }

    /** Change only the VPN shell. Failed edits first restore the exact old
     * policy; never widen a failed whitelist to all applications. */
    private fun transition(plan: VpnPlan, epoch: Long, persist: Boolean) {
        requireCurrent(epoch)
        val before = CoreRuntime.current.plan
        CoreRuntime.current = CoreRuntime(this, epoch = epoch)
        try {
            startNative(plan, config, epoch)
            if (persist) plan.save(this, epoch)
            requireCurrent(epoch)
            CoreRuntime.current = CoreRuntime(this, endpoint, plan, epoch = epoch)
        } catch (_: Exception) {
            var reason = "VPN 启动或保存失败"
            if (before != null && !stopping && epoch == VpnPlan.epoch.get()) {
                try {
                    startNative(before, config, epoch)
                    requireCurrent(epoch)
                    CoreRuntime.current = CoreRuntime(this, endpoint, before, epoch = epoch)
                } catch (_: Exception) {
                    reason += "；恢复原 VPN 策略失败"
                }
            }
            if (CoreRuntime.current.plan == null) {
                // A queued OFF/revoke owns the next epoch. Tear down only this
                // attempt; do not start a local engine on the newer lease.
                if (stopping || epoch != VpnPlan.epoch.get()) {
                    stopNative()
                    throw Failure("内核或 VPN 授权状态已更改")
                }
                reason += "；VPN 未开启"
                fallback(reason, epoch)
            }
            throw Failure(reason)
        }
    }

    private fun fallback(warning: String?, epoch: Long) {
        requireCurrent(epoch)
        CoreRuntime.current = CoreRuntime(this, epoch = epoch)
        try {
            startNative(null, config, epoch)
            requireCurrent(epoch)
            CoreRuntime.current = CoreRuntime(this, endpoint, error = warning, epoch = epoch)
        } catch (_: Exception) {
            stopNative()
            requireCurrent(epoch)
            val message = (warning?.plus("；") ?: "") + "恢复本地内核失败"
            CoreRuntime.current = CoreRuntime(error = message)
            throw Failure(message)
        }
    }

    private fun turnOff(disabled: VpnPlan.Disabled, stop: Boolean) {
        try {
            if (stop) {
                stopNative()
                CoreRuntime.current = CoreRuntime()
            } else if (disabled.epoch == VpnPlan.epoch.get() && CoreRuntime.current.service === this) {
                val current = CoreRuntime.current
                if (current.plan != null || current.endpoint == null) {
                    // An interrupted transition deliberately leaves no endpoint.
                    fallback(null, disabled.epoch)
                } else {
                    CoreRuntime.current = CoreRuntime(this, endpoint, epoch = disabled.epoch)
                }
            }
        } finally {
            try {
                disabled.getChecked()
            } catch (failure: Failure) {
                // The Activity might be gone before it can display the error.
                warn(requireNotNull(failure.message))
                throw failure
            }
        }
    }

    // Engine retries keep the VPN descriptor and underlying network monitor.
    // Drop all work tied to the old controller before reusing its port.
    private fun closeEngine() {
        retry.removeCallbacksAndMessages(null)
        traffic?.close()
        traffic = null
        val old = engine
        engine = null
        old?.close()
    }

    private fun stopNative() {
        networkMonitor.stop()
        val original = tunnel
        tunnel = null
        try {
            closeEngine()
        } finally {
            try {
                original?.close()
            } catch (_: IOException) {
                // Revocation may already have closed the descriptor.
            }
        }
    }

    private fun notifyNetworkChanged() {
        if (stopping || !networkRefreshQueued.compareAndSet(false, true)) return
        operations.execute {
            networkRefreshQueued.set(false)
            if (!stopping && CoreRuntime.current.service === this && CoreRuntime.current.endpoint != null) {
                try {
                    engine?.networkChanged()
                } catch (_: android.os.RemoteException) {
                    // The binding's disconnect callback owns recovery.
                }
            }
        }
    }

    private fun startNative(plan: VpnPlan?, file: File, epoch: Long) {
        requireCurrent(epoch)
        stopNative()
        requireCurrent(epoch)
        if (plan != null) tunnel = establishTunnel(plan, runtimeIpv6Enabled(file))
        launchEngine(file, epoch)
        networkMonitor.start()
        if (plan != null) {
            notifications.startConnecting()
            onVpnEngineReady(plan)
        }
    }

    private fun onVpnEngineReady(plan: VpnPlan) {
        traffic = VpnTrafficMonitor(endpoint.controller, endpoint.secret) { up, down ->
            if (!stopping && CoreRuntime.current.plan === plan) notifications.updateSpeed(up, down)
        }.also { it.start() }
        plan.recovery.ready(SystemClock.elapsedRealtime())
        if (plan.recovery.retries == 0) return
        val binding = requireNotNull(engine)
        retry.postDelayed({
            operations.execute {
                val state = CoreRuntime.current
                // An older engine may have used this very same plan.
                if (stopping || engine !== binding || binding.lost || state.service !== this ||
                    state.plan !== plan || !state.started) return@execute
                if (plan.clearRetries(this, state.epoch) == VpnPlan.Update.FAILED && state.started) {
                    warn("无法保存内核运行状态")
                }
            }
        }, VpnRecovery.STABLE_MS)
    }

    private fun launchEngine(file: File, epoch: Long) {
        requireCurrent(epoch)
        // Reconcile an interrupted publication before reusing a saved runtime.
        if (::config.isInitialized && file == config) publication.recover()
        requireCurrent(epoch)
        val binding = EngineBinding(this) { lost -> operations.execute { recoverEngine(lost) } }
        engine = binding
        val port = binding.start(file, tunnel, endpoint) { requireCurrent(epoch) }
        requireCurrent(epoch)
        if (port == -1) throw Failure("内核启动失败", "config_invalid")
        if (port !in 1..65535) throw Failure("内核启动失败")
        endpoint = CoreEndpoint(endpoint.controller, endpoint.secret, port)
    }

    private fun recoverEngine(lost: EngineBinding) {
        val current = CoreRuntime.current
        if (stopping || current.service !== this || engine !== lost || current.endpoint == null) return
        if (current.epoch != VpnPlan.epoch.get()) return
        invalidateEngine(current, "本地内核已退出")
    }

    private fun invalidateEngine(current: CoreRuntime, reason: String) {
        // Invalidate first. Neither a live HTTP listener nor a stale Binder
        // callback proves that the engine is running the committed profile.
        val recovering = CoreRuntime(this, plan = current.plan, epoch = current.epoch)
        CoreRuntime.current = recovering
        if (current.plan == null) stopNative() else closeEngine()
        // A queued OFF/revoke owns the replacement, even for local-only mode.
        if (stopping || current.epoch != VpnPlan.epoch.get()) return
        if (current.plan == null) {
            CoreRuntime.current = CoreRuntime(error = reason)
            settle()
            return
        }
        // Keep the OS-owned VPN network and original descriptor throughout a
        // short engine restart. A retry cannot resurrect a revoked session.
        current.plan.recovery.lost(SystemClock.elapsedRealtime())
        scheduleEngine(recovering)
    }

    private fun reserveRetry(plan: VpnPlan, epoch: Long): Long {
        requireCurrent(epoch)
        return when (val result = plan.reserveRetry(this, epoch)) {
            is VpnRetry.Reserved -> result.delay
            VpnRetry.Paused -> throw Failure(RECOVERY_PAUSED)
            VpnRetry.StorageFailure -> throw Failure("无法保存内核恢复状态")
            VpnRetry.Superseded -> throw Failure("内核或 VPN 授权状态已更改")
        }
    }

    private fun scheduleEngine(current: CoreRuntime) {
        val plan = requireNotNull(current.plan)
        val delay = try {
            reserveRetry(plan, current.epoch)
        } catch (failure: Failure) {
            // Let a concurrent OFF/revoke handle its own cleanup and reply.
            if (stopping || current.epoch != VpnPlan.epoch.get()) return
            stopNative()
            if (stopping || current.epoch != VpnPlan.epoch.get()) return
            CoreRuntime.current = CoreRuntime(error = failure.message)
            settle()
            return
        }
        retry.postDelayed({
            operations.execute {
                if (stopping || CoreRuntime.current !== current || current.epoch != VpnPlan.epoch.get()) return@execute
                try {
                    launchEngine(config, current.epoch)
                    onVpnEngineReady(plan)
                    CoreRuntime.current = CoreRuntime(this, endpoint, plan, epoch = current.epoch)
                } catch (_: Exception) {
                    closeEngine()
                    if (!stopping && current.epoch == VpnPlan.epoch.get()) scheduleEngine(current)
                }
            }
        }, delay)
    }

    private fun establishTunnel(plan: VpnPlan, ipv6: Boolean): ParcelFileDescriptor {
        val builder = Builder()
            .setSession("Clash-X")
            .setMtu(9000)
            // Must match the fixed fake-IP subnet used by mihomo/sing-tun.
            .addAddress("198.18.0.1", 30)
            .addRoute("0.0.0.0", 0)
            .addDnsServer("198.18.0.2")
        if (ipv6) {
            // The VPN interface follows the runtime's outer ipv6 switch.
            builder.addAddress("fdfe:dcba:9876::1", 126)
            builder.addRoute("::", 0)
            builder.addDnsServer("fdfe:dcba:9876::2")
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        builder.setBlocking(false)
        if (plan.mode == "whitelist") builder.addAllowedApplication(packageName)
        if (plan.mode != "all") {
            for (pkg in plan.packages) {
                if (pkg == packageName) continue
                try {
                    if (plan.mode == "whitelist") builder.addAllowedApplication(pkg)
                    else builder.addDisallowedApplication(pkg)
                } catch (_: PackageManager.NameNotFoundException) {
                    // The selected app may have been uninstalled since the last launch.
                }
            }
        }
        return builder.establish() ?: throw Failure("系统拒绝了 VPN 连接")
    }

    override fun onRevoke() {
        val disabled = disable(this)
        operations.execute {
            try {
                if (!stopping && CoreRuntime.current.service === this) turnOff(disabled, stop = false)
                else disabled.getChecked()
            } catch (error: Exception) {
                warn((error as? Failure)?.message ?: "撤销 VPN 授权后恢复失败")
            } finally {
                settle()
            }
        }
    }

    override fun onDestroy() {
        stopping = true
        notifications.hide()
        operations.execute {
            try {
                stopNative()
            } finally {
                if (CoreRuntime.current.service === this) CoreRuntime.current = CoreRuntime()
            }
        }
        super.onDestroy()
    }

    private class Failure(message: String, val code: String = "core_command_failed") : Exception(message)

    companion object {
        private val operations = Executors.newSingleThreadExecutor()
        private val MODE = Regex("^mode: (rule|global|direct)$", RegexOption.MULTILINE)
        // NUL is not legal YAML; input comments can't be mistaken for a service header.
        private const val LOCAL = "\u0000CX1 local\n"
        private const val SUBSCRIPTION = "\u0000CX1 subscription\n"
        private const val MAX_YAML_BYTES = 16L shl 20 // cxcore.maxControllerBody, excluding the ASCII header
        private const val ROLLBACK_FAILED = "旧配置恢复失败"
        private const val RECOVERY_PAUSED = "内核恢复失败"
        private class Lease(val client: Long, val id: String = UUID.randomUUID().toString())
        @Volatile private var owner: Lease? = null
        @Volatile private var latestClient = 0L

        /** QS tile state: same snapshot the UI reads, in-process. */
        internal fun vpnActive(): Boolean {
            val state = CoreRuntime.current
            return state.started && state.plan != null
        }

        /**
         * QS tile ON: start the kernel/VPN directly, without opening the
         * app, when consent is already granted and a plan was committed
         * before. NEEDS_APP only when the app UI is genuinely needed (no
         * consent yet, or no saved plan/config to restore).
         *
         * When no service is running, the foreground-service start is
         * issued synchronously on the caller's thread: Android 12+
         * restricts background FGS starts and a QS tile click is not on
         * the exemption list (issuetracker 299506164 on Android 14,
         * 377528724 on 15), so startForegroundService can throw
         * ForegroundServiceStartNotAllowedException. Learning that here,
         * synchronously, lets the tile fall back to a transparent
         * trampoline activity (visible-activity exemption) instead of
         * silently doing nothing. The restore itself still runs on the
         * serial worker.
         */
        internal fun tileTurnOn(context: Context): TileStart {
            if (vpnActive()) return TileStart.STARTED
            if (prepare(context) != null) return TileStart.NEEDS_APP
            val epoch = VpnPlan.epoch.get()
            val saved = VpnPlan.loadLast(context) ?: return TileStart.NEEDS_APP
            val existing = CoreRuntime.current.service
            if ((existing == null || existing.stopping) &&
                !File(File(context.filesDir, "ClashX/core"), saved.file).isFile) {
                return TileStart.NEEDS_APP
            }
            // Explicit tap: fresh recovery budget. Begin the FGS start now
            // if no live service can take the restore.
            val ticket = if (existing == null || existing.stopping) {
                try {
                    CoreCommandResult.begin(context, true)
                } catch (_: Exception) {
                    return TileStart.FOREGROUND_BLOCKED
                }
            } else null
            operations.execute {
                var started: ClashXVpnService? = null
                try {
                    val current = CoreRuntime.current
                    val service = current.service
                    when {
                        ticket != null -> {
                            started = ticket.await(true)
                            if (CoreRuntime.current.plan == null) {
                                val plan = VpnPlan(saved.mode, saved.packages, saved.file)
                                started.restore(plan, epoch, persist = true)
                            }
                        }
                        current.plan != null -> Unit // already on or restoring
                        service != null && !service.stopping && current.endpoint != null -> {
                            // Local kernel already running: switch the VPN
                            // shell onto the live config, like the UI switch.
                            val plan = VpnPlan(saved.mode, saved.packages,
                                service.configName() ?: saved.file)
                            service.transition(plan, epoch, persist = true)
                        }
                        service != null && !service.stopping -> {
                            val plan = VpnPlan(saved.mode, saved.packages,
                                service.configName() ?: saved.file)
                            service.restore(plan, epoch, persist = true)
                        }
                        else -> throw Failure("启动 VPN 失败，请打开应用重试")
                    }
                } catch (error: Exception) {
                    tileWarn((error as? Failure)?.message ?: "启动 VPN 失败，请打开应用重试")
                } catch (_: LinkageError) {
                    tileWarn("加载原生内核失败")
                } finally {
                    // Settle the service this tap started even if restore
                    // failed before it published itself, or its foreground
                    // notification would linger (attach() does the same).
                    (started ?: CoreRuntime.current.service)?.settle()
                    ClashXTileService.requestUpdate(context)
                }
            }
            return TileStart.STARTED
        }

        private fun tileWarn(message: String) {
            val service = CoreRuntime.current.service
            if (service != null) service.warn(message)
            else CoreRuntime.current = CoreRuntime(error = message)
        }

        /** QS tile OFF: same durable disable + local fallback as the UI switch. */
        internal fun tileTurnOff(context: Context) {
            val disabled = disable(context)
            operations.execute {
                try {
                    val service = CoreRuntime.current.service
                    if (service != null && !service.stopping) {
                        service.turnOff(disabled, stop = false)
                    } else {
                        disabled.getChecked()
                    }
                } catch (error: Exception) {
                    tileWarn((error as? Failure)?.message ?: "关闭 VPN 失败，请重新连接")
                } finally {
                    CoreRuntime.current.service?.settle()
                    ClashXTileService.requestUpdate(context)
                }
            }
        }

        const val ACTION_START_CORE = "com.clashx.app.action.START_CORE"
        const val ACTION_VPN_ON = "com.clashx.app.action.VPN_ON"

        private fun owns(client: Long, call: MethodCall): Boolean {
            val lease = owner ?: return false
            return client == lease.client && lease.id == call.argument<String>("lease")
        }

        internal fun mayPrepare(client: Long, call: MethodCall): Boolean {
            val state = CoreRuntime.current
            return owns(client, call) && state.started && state.plan == null &&
                state.endpoint?.controller == call.argument<String>("controller") &&
                call.argument<Number>("epoch")?.toLong() == state.epoch
        }

        private fun disable(context: Context) = VpnPlan.disable(context.applicationContext)

        private fun VpnPlan.Disabled.getChecked() {
            if (!runCatching { saved.get() }.getOrDefault(false)) {
                throw Failure("无法保存 VPN 关闭状态")
            }
        }

        private fun superseded(): Nothing = throw Failure("Android 内核已由其他界面接管", "session_superseded")

        /** Fence the old UI and finish admitted work before a new UI proceeds.
         * Never hold this lock across Android, Go, disk, or client replies. */
        @Synchronized
        internal fun dispatch(context: Context, client: Long, call: MethodCall, result: MethodChannel.Result) {
            val method = call.method
            val attach = method == "getCoreConnection"
            if (attach || method == "syncCatalog") latestClient = maxOf(latestClient, client)
            val lease = if (attach && client == latestClient) {
                Lease(client).also { owner = it }
            } else null
            val off = method == "stopVpn" || method == "setVpnEnabled" && call.argument<Boolean>("enabled") == false
            val address = CoreRuntime.current.endpoint?.controller
            val disabled = if (off && owns(client, call) &&
                (address == null || address == call.argument<String>("controller")) &&
                (method == "stopVpn" || call.argument<Number>("epoch")?.toLong() == VpnPlan.epoch.get())) {
                disable(context)
            } else null
            operations.execute {
                try {
                    if (method == "syncCatalog") {
                        ProfilePublication(context).recover()
                        result.success(true)
                    } else if (method == "repairCatalog") {
                        if (client != latestClient) superseded()
                        if (CoreRuntime.current.service != null) throw Failure("内核已启动或正在恢复")
                        if (VpnPlan.load(context) != null) throw Failure("已保存 VPN 恢复设置")
                        if (client != latestClient) superseded()
                        ProfilePublication(context).repair(requireNotNull(call.argument<String>("catalogPath")))
                        result.success(true)
                    } else if (attach) {
                        if (lease == null || owner !== lease) superseded()
                        result.success(attach(context, lease))
                    } else {
                        if (owner == null) throw Failure("内核服务已停止", "core_stopped")
                        if (disabled == null && !owns(client, call)) superseded()
                        if (off && disabled == null) throw Failure("内核或 VPN 授权状态已更改")
                        if (method == "getVpnState") {
                            result.success(CoreRuntime.current.toMap(owner?.id))
                        } else {
                            command(context, call, disabled)
                            result.success(true)
                        }
                    }
                } catch (error: Failure) {
                    result.error(error.code, error.message, null)
                } catch (_: Exception) {
                    result.error("core_command_failed", "内核操作失败", null)
                } catch (_: LinkageError) {
                    result.error("core_command_failed", "加载原生内核失败", null)
                }
            }
        }

        // Both Always-on and a reattaching UI can request restoration. Neither
        // request is an explicit user enable, so both obey the same pause.
        private fun automaticPlan(context: Context): VpnPlan? {
            val plan = VpnPlan.load(context) ?: return null
            if (plan.mayRestore(context)) return plan
            val current = CoreRuntime.current
            if (current.service == null && current.error == null) {
                CoreRuntime.current = CoreRuntime(error = RECOVERY_PAUSED)
            }
            return null
        }

        private fun attach(context: Context, lease: Lease): Map<String, Any?> {
            if (CoreRuntime.current.service == null) {
                ProfilePublication(context).recover()
                val epoch = VpnPlan.epoch.get()
                val plan = automaticPlan(context)
                if (plan != null) {
                    var service: ClashXVpnService? = null
                    try {
                        service = CoreCommandResult.start(context, true)
                        service.restore(plan, epoch)
                    } catch (error: Exception) {
                        if (CoreRuntime.current.service == null) {
                            CoreRuntime.current = CoreRuntime(error = (error as? Failure)?.message
                                ?: "自动恢复 VPN 失败")
                        }
                    } finally {
                        service?.settle()
                    }
                }
            }
            if (owner !== lease) superseded()
            val state = CoreRuntime.current
            if (state.service != null && !state.started) throw Failure("内核正在恢复", "core_stopped")
            val endpoint = state.endpoint
            return mapOf("lease" to lease.id, "controller" to endpoint?.controller,
                "secret" to endpoint?.secret, "mixedPort" to endpoint?.mixedPort)
        }

        private fun command(context: Context, call: MethodCall, disabled: VpnPlan.Disabled?) {
            val state = CoreRuntime.current
            val method = call.method
            if (state.endpoint != null && state.endpoint.controller != call.argument<String>("controller")) {
                throw Failure("内核会话已更换", "core_stopped")
            }
            if (method == "startCore") {
                if (state.service != null) throw Failure("内核已启动", "core_stopped")
                val epoch = VpnPlan.epoch.get()
                val service = CoreCommandResult.start(context, false)
                try {
                    service.startLocal(call, epoch)
                } finally {
                    service.settle()
                }
                return
            }
            val service = state.service
            if (service == null || service.stopping) {
                disabled?.getChecked()
                if (method == "stopVpn" && disabled != null) return
                throw Failure("内核服务已停止", "core_stopped")
            }
            try {
                if (disabled != null) {
                    service.turnOff(disabled, stop = method == "stopVpn")
                    return
                }
                if (!state.started) throw Failure("内核正在恢复")
                val epoch = call.argument<Number>("epoch")?.toLong() ?: throw Failure("缺少内核操作版本")
                service.requireCurrent(epoch)
                when (method) {
                    "applyConfig", "setMode" -> service.mutate(call, epoch)
                    "refreshRules" -> service.switchPlan(call, epoch)
                    "setVpnEnabled" -> {
                        require(call.argument<Boolean>("enabled") == true)
                        if (CoreCommandResult.start(context, true) !== service) throw Failure("内核会话已更换", "core_stopped")
                        service.switchPlan(call, epoch)
                    }
                    else -> throw Failure("未知内核操作")
                }
            } finally {
                service.settle()
            }
        }
    }
}
