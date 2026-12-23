package com.clashx.app

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.RemoteException
import android.os.SystemClock
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** This binding belongs to one native process generation. Only the VPN worker
 * may open/close it. Callbacks on Android's main looper never wait for Go. */
internal class EngineBinding(
    context: Context,
    private val onLost: (EngineBinding) -> Unit,
) : ServiceConnection, AutoCloseable {
    // Cleanup runs on the VPN worker and can outlive the service's onDestroy.
    private val context = context.applicationContext
    private val ready = CompletableFuture<IRuntimeEngine>()
    private var bound = false
    @Volatile private var closed = false
    private val lossReported = AtomicBoolean(false)
    val lost get() = lossReported.get()
    private lateinit var remote: IRuntimeEngine

    fun start(file: File, tunnel: ParcelFileDescriptor?, endpoint: CoreEndpoint, beforeStart: () -> Unit): Int {
        // A failed bind can still register a ServiceDispatcher.
        bound = true
        check(context.bindService(Intent(context, EngineService::class.java), this, Context.BIND_AUTO_CREATE))
        remote = ready.get(8, TimeUnit.SECONDS)
        return call(EngineDeadline.CONFIG_MS) { deadline ->
            beforeStart()
            remote.start(file.absolutePath, tunnel, endpoint.controller, endpoint.secret, deadline)
        }
    }

    fun reload(file: File): RuntimeChange = try {
        RuntimeChange.fromReloadCode(call(EngineDeadline.CONFIG_MS) { remote.reload(file.absolutePath, it) })
    } catch (_: RemoteException) {
        // A lost reply can follow a successful apply. Do not issue a second
        // reload against this generation, even if the binder is still alive.
        RuntimeChange.UNCONFIRMED
    }

    fun networkChanged() = call(EngineDeadline.CONTROL_MS) { remote.networkChanged(it) }

    private fun <T> call(timeoutMs: Long, invoke: (Long) -> T): T {
        if (lost) throw RemoteException("内核连接已断开")
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        return try {
            EngineDeadline.call(timeoutMs + EngineDeadline.REPLY_GRACE_MS) {
                check(!lost && SystemClock.elapsedRealtime() < deadline)
                invoke(deadline)
            }.also { check(!lost && SystemClock.elapsedRealtime() <= deadline + EngineDeadline.REPLY_GRACE_MS) }
        } catch (_: Exception) {
            disconnected()
            throw RemoteException("内核调用超时或连接已断开")
        }
    }

    override fun onServiceConnected(name: ComponentName, binder: IBinder) {
        ready.complete(IRuntimeEngine.Stub.asInterface(binder))
    }

    override fun onServiceDisconnected(name: ComponentName) = disconnected()
    override fun onBindingDied(name: ComponentName) = disconnected()
    override fun onNullBinding(name: ComponentName) = disconnected()

    private fun disconnected() {
        if (closed || !lossReported.compareAndSet(false, true)) return
        ready.completeExceptionally(IllegalStateException("内核进程已退出"))
        onLost(this)
    }

    override fun close() {
        if (closed) return
        closed = true
        try {
            if (!lost && ::remote.isInitialized) call(EngineDeadline.CONTROL_MS) { remote.stop(it) }
        } catch (_: RemoteException) {
            // Even when Binder cannot acknowledge stop, release this generation.
        } finally {
            if (bound) {
                bound = false
                try {
                    context.unbindService(this)
                } catch (_: IllegalArgumentException) {
                    // Android already unregistered the connection.
                }
            }
        }
    }
}
