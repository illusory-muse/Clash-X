package com.clashx.app

import android.app.Service
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.RemoteException
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.common.StandardMethodCodec
import java.io.DataInputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/** Private command port in :vpn. Unbinding an Activity releases only its
 * control connection, not the independently started VpnService. */
class RuntimeControlService : Service() {
    private val input = Executors.newSingleThreadExecutor()
    private val channel = Messenger(Handler(Looper.getMainLooper()) { message ->
        val data = message.data
        val target = message.replyTo
        // Destruction and admission both run on the main looper. A Messenger
        // may still have messages queued after the Activity has unbound.
        if (message.sendingUid != Process.myUid() || target == null || input.isShutdown) {
            runCatching { data.pipe()?.close() }
            if (target != null && message.sendingUid == Process.myUid()) {
                Reply(message.what, target).error("core_stopped", "内核控制连接已关闭", null)
            }
            return@Handler true
        }
        val reply = Reply(message.what, target)
        input.execute {
            try {
                val bytes = data.pipe()?.let { fd ->
                    DataInputStream(ParcelFileDescriptor.AutoCloseInputStream(fd)).use { stream ->
                        val count = data.getInt("size")
                        require(count in 1..MAX_CALL_BYTES)
                        ByteArray(count).also { stream.readFully(it) }
                    }
                } ?: requireNotNull(data.getByteArray("call"))
                val client = data.getLong("client")
                val call = StandardMethodCodec.INSTANCE.decodeMethodCall(ByteBuffer.wrap(bytes))
                if (call.method == "prepareVpn") {
                    reply.success(ClashXVpnService.mayPrepare(client, call))
                } else {
                    ClashXVpnService.dispatch(applicationContext, client, call, reply)
                }
            } catch (_: Exception) {
                reply.error("transport", "无法读取内核命令", null)
            }
        }
        true
    })

    @Suppress("DEPRECATION")
    private fun Bundle.pipe() = getParcelable<ParcelFileDescriptor>("pipe")

    override fun onBind(intent: Intent): IBinder = channel.binder

    override fun onDestroy() {
        input.shutdown()
        super.onDestroy()
    }

    private class Reply(val id: Int, val target: Messenger) : MethodChannel.Result {
        override fun success(result: Any?) = send(null, result)
        override fun error(code: String, message: String?, details: Any?) = send(code, message)
        override fun notImplemented() = send("unsupported", "未知内核命令")

        private fun send(error: String?, value: Any?) {
            val reply = Message.obtain(null, id)
            if (error != null) reply.data.putString("error", error)
            reply.data.putByteArray("result", StandardMessageCodec.INSTANCE.encodeMessage(value)?.bytes())
            try {
                target.send(reply)
            } catch (_: RemoteException) {
                // The UI died. Its successor will read the committed service state.
            }
        }
    }

    companion object {
        const val MAX_CALL_BYTES = 20 shl 20
    }
}

internal fun ByteBuffer.bytes(): ByteArray {
    val data = ByteArray(position())
    rewind()
    get(data)
    return data
}
