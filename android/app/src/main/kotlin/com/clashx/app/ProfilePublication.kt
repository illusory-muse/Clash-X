package com.clashx.app

import android.content.Context
import android.system.Os
import java.io.File

/** The catalog rename is the commit point. Only the VPN worker touches the
 * pending file and recovery copies. If it dies before that rename, restore the
 * previous runtime before either Always-on or a new UI reads the selection. */
internal class ProfilePublication(context: Context) {
    private val directory = File(context.filesDir, "ClashX")
    private val home = File(directory, "core")
    private val catalog = File(directory, "profiles-v2.json")
    private val pending = File(directory, ".profiles.pending")

    private fun backup(target: File) = File(directory, ".${target.name}.previous")

    fun recover() {
        val interrupted = pending.exists()
        for (name in listOf(VpnPlan.PRIMARY, VpnPlan.ALTERNATE)) {
            val target = File(home, name)
            val previous = backup(target)
            if (!previous.exists()) continue
            if (interrupted) Os.rename(previous.path, target.path)
            else check(previous.delete())
        }
        if (interrupted) check(pending.delete())
    }

    private fun stagedCatalog(stagedPath: String): File {
        val staged = File(stagedPath).canonicalFile
        require(staged.name == catalog.name && staged.parentFile?.parentFile == directory.canonicalFile)
        require(staged.parentFile!!.name.startsWith(".catalog-") && staged.isFile && staged.length() in 1..(64L shl 20))
        return staged
    }

    /** A rejected local start has no live YAML to reload or roll back. */
    fun repair(stagedPath: String) {
        val staged = stagedCatalog(stagedPath)
        recover()
        Os.rename(staged.path, catalog.path)
    }

    fun publish(stagedPath: String, candidate: File, target: File) {
        val staged = stagedCatalog(stagedPath)
        require(target.parentFile == home && target.name in setOf(VpnPlan.PRIMARY, VpnPlan.ALTERNATE))
        recover()
        val previous = backup(target)
        Os.rename(staged.path, pending.path)
        try {
            if (target.exists()) Os.rename(target.path, previous.path)
            Os.rename(candidate.path, target.path)
            Os.rename(pending.path, catalog.path)
        } catch (failure: Exception) {
            recover()
            throw failure
        }
        previous.delete()
    }
}
