package com.clashx.app

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean

/** Binder cannot interrupt an in-flight native call. The VPN worker bounds
 * its wait independently of the watchdog running in the :engine process. */
internal object EngineDeadline {
    const val CONFIG_MS = 12_000L
    const val CONTROL_MS = 2_000L
    const val REPLY_GRACE_MS = 500L

    // One worker across all bindings. A frozen process must never accumulate
    // more RPC threads or replay a queue of abandoned starts on recovery.
    private val calls = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(1),
        { task -> Thread(task, "engine-binder").apply { isDaemon = true } },
    )
    private val watchdog = ScheduledThreadPoolExecutor(1) { task ->
        Thread(task, "engine-watchdog").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }

    fun <T> call(timeoutMs: Long, invoke: () -> T): T {
        val pending = calls.submit<T> { invoke() }
        try {
            return pending.get(timeoutMs, TimeUnit.MILLISECONDS)
        } finally {
            // Interrupting a Binder thread cannot cancel the remote operation.
            // Suppress a queued invocation and discard a late reply.
            if (pending.cancel(false)) calls.purge()
        }
    }

    /** Called under the engine ownership lock, including during onDestroy.
     * Only the operation that won the timeout race may retire this process. */
    fun <T> supervise(remainingMs: Long, onTimeout: () -> Unit, invoke: () -> T): T {
        check(remainingMs > 0) { "内核命令已过期" }
        val armed = AtomicBoolean(true)
        val alarm = watchdog.schedule({
            if (armed.compareAndSet(true, false)) onTimeout()
        }, remainingMs, TimeUnit.MILLISECONDS)
        try {
            val result = invoke()
            if (!armed.compareAndSet(true, false)) throw TimeoutException()
            return result
        } finally {
            armed.set(false)
            alarm.cancel(false)
        }
    }
}
