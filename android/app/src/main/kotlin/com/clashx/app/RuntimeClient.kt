package com.clashx.app

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import android.os.RemoteException
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.common.StandardMethodCodec
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/** One Activity, one private Binder connection. A lost reply must not cause
 * replay of a mutation; only a fresh attach can acquire the new service. */
internal class RuntimeClient(private val context: Context) : ServiceConnection {
    private val client = SystemClock.elapsedRealtimeNanos()
    private val main = Handler(Looper.getMainLooper())
    private val writer = Executors.newSingleThreadExecutor()
    private var bound = false
    private var closed = false
    private var remote: Messenger? = null
    private var serial = 0
    private val pending = mutableMapOf<Int, MethodChannel.Result>()
    private val waiting = mutableMapOf<Int, MethodCall>()
    private val replies = Messenger(Handler(Looper.getMainLooper()) { message ->
        val result = pending.remove(message.what)
        if (result != null) {
            val data = message.data
            val value = StandardMessageCodec.INSTANCE.decodeMessage(data.getByteArray("result")?.let { ByteBuffer.wrap(it) })
            val error = data.getString("error")
            if (error == null) result.success(value) else result.error(error, value as? String, null)
        }
        true
    })

    fun send(call: MethodCall, result: MethodChannel.Result) {
        if (closed) return result.error("session_superseded", "界面已关闭", null)
        val id = ++serial
        pending[id] = result
        main.postDelayed({
            waiting.remove(id)
            pending.remove(id)?.error("transport_timeout", "等待内核响应超时", null)
        }, 24000)
        val target = remote
        if (target != null) {
            transmit(target, id, call)
            return
        }
        waiting[id] = call
        if (bound) return
        val intent = Intent(context, RuntimeControlService::class.java)
        // Android may allocate a dispatcher even when the bind fails.
        bound = true
        try {
            if (!context.bindService(intent, this, Context.BIND_AUTO_CREATE)) disconnected()
        } catch (_: SecurityException) {
            disconnected()
        }
    }

    private fun transmit(target: Messenger, id: Int, call: MethodCall) {
        val bytes = StandardMethodCodec.INSTANCE.encodeMethodCall(call).bytes()
        if (bytes.size > RuntimeControlService.MAX_CALL_BYTES) {
            pending.remove(id)?.error("too_large", "运行时配置过大", null)
            return
        }
        val message = Message.obtain(null, id)
        message.replyTo = replies
        message.data.putLong("client", client)
        try {
            if (bytes.size <= 64 * 1024) {
                message.data.putByteArray("call", bytes)
                target.send(message)
                return
            }
            // Never send large profiles or app lists inline through Binder.
            val (read, write) = ParcelFileDescriptor.createPipe()
            try {
                read.use {
                    message.data.putInt("size", bytes.size)
                    message.data.putParcelable("pipe", it)
                    target.send(message)
                }
            } catch (failure: Exception) {
                write.close()
                throw failure
            }
            writer.execute {
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(write).use { it.write(bytes) }
                } catch (_: IOException) {
                    main.post { pending.remove(id)?.error("transport", "配置传输中断", null) }
                }
            }
        } catch (_: RemoteException) {
            disconnected()
        } catch (_: IOException) {
            pending.remove(id)?.error("transport", "无法传输配置", null)
        }
    }

    override fun onServiceConnected(name: ComponentName, binder: IBinder) {
        if (closed) return
        val target = Messenger(binder)
        remote = target
        val queued = waiting.toMap()
        waiting.clear()
        for ((id, call) in queued) {
            if (remote !== target) break
            transmit(target, id, call)
        }
    }

    override fun onServiceDisconnected(name: ComponentName) = disconnected()
    override fun onBindingDied(name: ComponentName) = disconnected()
    override fun onNullBinding(name: ComponentName) = disconnected()

    private fun disconnected() {
        remote = null
        if (bound) {
            bound = false
            try {
                context.unbindService(this)
            } catch (_: IllegalArgumentException) {
                // Android already unregistered the connection.
            }
        }
        val abandoned = pending.values.toList()
        pending.clear()
        waiting.clear()
        for (result in abandoned) {
            if (closed) result.error("session_superseded", "界面已关闭", null)
            else result.error("core_stopped", "内核服务已停止", null)
        }
    }

    fun close() {
        closed = true
        main.removeCallbacksAndMessages(null)
        disconnected()
        writer.shutdown()
    }
}
