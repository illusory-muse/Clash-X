package com.clashx.app

/** REJECTED means the engine verified the old runtime. A failed rollback
 * leaves no such guarantee, even when the controller still answers probes. */
internal enum class RuntimeChange {
    APPLIED, UNCHANGED, REJECTED, UNCONFIRMED;

    companion object {
        fun fromReloadCode(code: String?) = when (code) {
            null -> APPLIED
            "rejected" -> REJECTED
            // "unconfirmed", legacy diagnostics and unknown codes all invalidate.
            else -> UNCONFIRMED
        }
    }
}

internal sealed interface RuntimeResult {
    data object Published : RuntimeResult
    data object Rejected : RuntimeResult
    data class Restored(val cause: Exception) : RuntimeResult
    data object Unconfirmed : RuntimeResult
}

/** The VPN worker owns ordering. A missing apply reply may follow a successful
 * change, so restore the previous version before claiming it is still live. */
internal fun commitRuntime(
    apply: () -> RuntimeChange,
    publish: () -> Unit,
    recoverCatalog: () -> Unit,
    restoreEngine: () -> Unit,
): RuntimeResult {
    var reloadEngine = true
    var publishing = false
    try {
        when (apply()) {
            RuntimeChange.REJECTED -> return RuntimeResult.Rejected
            RuntimeChange.UNCONFIRMED -> return RuntimeResult.Unconfirmed
            RuntimeChange.UNCHANGED -> reloadEngine = false
            RuntimeChange.APPLIED -> Unit
        }
        publishing = true
        publish()
        return RuntimeResult.Published
    } catch (cause: Exception) {
        return try {
            // A failed rename can leave the candidate at the live path.
            if (publishing) recoverCatalog()
            if (reloadEngine) restoreEngine()
            RuntimeResult.Restored(cause)
        } catch (_: Exception) {
            RuntimeResult.Unconfirmed
        }
    }
}
