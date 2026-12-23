package com.clashx.app

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean

fun main() {
    // A timed-out Binder transaction may keep running. The VPN worker must
    // regain control and no command that expired behind it may run later.
    val started = CountDownLatch(1)
    val release = CountDownLatch(1)
    val replayed = AtomicBoolean(false)
    check(EngineDeadline.call(2000) { 1 } == 1)
    try {
        val timeout = runCatching {
            EngineDeadline.call(150) {
                started.countDown()
                check(release.await(5, TimeUnit.SECONDS))
                "late"
            }
        }.exceptionOrNull()
        check(timeout is TimeoutException && started.count == 0L)
        repeat(3) {
            val queued = runCatching { EngineDeadline.call(25) { replayed.set(true) } }
            check(queued.exceptionOrNull() is TimeoutException)
        }
    } finally {
        release.countDown()
    }
    check(EngineDeadline.call(2000) { "current" } == "current")
    check(!replayed.get())

    // Receiver rejects work that arrived after expiry. Success and ordinary
    // failure must both disarm their alarms before the next generation runs.
    val retired = AtomicBoolean(false)
    fun retire() = retired.set(true)
    val expired = runCatching { EngineDeadline.supervise(0, ::retire) { replayed.set(true) } }
    check(expired.isFailure && !replayed.get())
    check(EngineDeadline.supervise(100, ::retire) { 7890 } == 7890)
    val rejection = runCatching { EngineDeadline.supervise(100, ::retire) { error("rejected") } }
    check(rejection.exceptionOrNull()?.message == "rejected")

    // Cause the watchdog to win the race while JNI is still blocked.
    val alarm = CountDownLatch(1)
    val hung = runCatching {
        EngineDeadline.supervise(200, alarm::countDown) {
            check(alarm.await(3, TimeUnit.SECONDS))
            "must never be accepted"
        }
    }
    check(hung.exceptionOrNull() is TimeoutException)
    check(!retired.get())
}
