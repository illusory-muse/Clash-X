package com.clashx.app

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.RemoteException
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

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
    @Volatile var lost = false
        private set
    private lateinit var remote: IRuntimeEngine

    fun start(file: File, tunnel: ParcelFileDescriptor?, endpoint: CoreEndpoint, beforeStart: () -> Unit): Int {
        bound = context.bindService(Intent(context, EngineService::class.java), this, Context.BIND_AUTO_CREATE)
        check(bound)
        remote = ready.get(8, TimeUnit.SECONDS)
        beforeStart()
        return remote.start(file.absolutePath, tunnel, endpoint.controller, endpoint.secret)
    }

    fun reload(file: File): RuntimeChange = RuntimeChange.fromReloadCode(remote.reload(file.absolutePath))
    fun networkChanged() = remote.networkChanged()

    override fun onServiceConnected(name: ComponentName, binder: IBinder) {
        ready.complete(IRuntimeEngine.Stub.asInterface(binder))
    }

    override fun onServiceDisconnected(name: ComponentName) = disconnected()
    override fun onBindingDied(name: ComponentName) = disconnected()
    override fun onNullBinding(name: ComponentName) = disconnected()

    private fun disconnected() {
        if (lost || closed) return
        lost = true
        ready.completeExceptionally(IllegalStateException("内核进程已退出"))
        onLost(this)
    }

    override fun close() {
        if (closed) return
        closed = true
        try {
            if (!lost && ::remote.isInitialized) remote.stop()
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
