package com.clashx.app

import android.content.Context
import kotlin.system.exitProcess

fun main() {
    try {
        verifyTickets()
    } catch (failure: Throwable) {
        failure.printStackTrace()
        exitProcess(1)
    }
    exitProcess(0)
}

private fun verifyTickets() {
    val context = Context(71)
    val service = ClashXVpnService()

    // Two overlapping begins (tile double-tap, or tile tap while attach()
    // is starting) must both be deliverable, in either order. The old
    // single pending slot evicted the first ticket, whose await then
    // timed out after 8s.
    val first = CoreCommandResult.begin(context, foreground = true)
    val second = CoreCommandResult.begin(context, foreground = true)
    check(context.startedIntents.size == 2)
    check(CoreCommandResult.deliver(context.startedIntents[1], service))
    check(CoreCommandResult.deliver(context.startedIntents[0], service))
    check(first.await(foreground = true) === service)
    check(second.await(foreground = true) === service)
    // Await removes its own ticket: a late duplicate delivery misses.
    check(!CoreCommandResult.deliver(context.startedIntents[0], service))

    // A refused foreground start removes its ticket and throws at once,
    // without disturbing a ticket begun before it.
    val kept = CoreCommandResult.begin(context, foreground = true)
    context.refuseForeground = true
    check(runCatching { CoreCommandResult.begin(context, foreground = true) }.isFailure)
    context.refuseForeground = false
    check(CoreCommandResult.deliver(context.startedIntents.last(), service))
    check(kept.await(foreground = true) === service)
}
