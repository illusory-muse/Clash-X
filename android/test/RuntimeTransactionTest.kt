package com.clashx.app

// Run from android/ without Flutter, an emulator or an Android SDK:
// kotlinc app/src/main/kotlin/com/clashx/app/RuntimeTransaction.kt test/RuntimeTransactionTest.kt -include-runtime -d /tmp/clashx-runtime-test.jar
// java -jar /tmp/clashx-runtime-test.jar
fun main() {
    check(RuntimeChange.fromReloadCode(null) == RuntimeChange.APPLIED)
    check(RuntimeChange.fromReloadCode("rejected") == RuntimeChange.REJECTED)
    for (code in listOf("unconfirmed", "", "future-status", "配置无效，已保留原配置")) {
        check(RuntimeChange.fromReloadCode(code) == RuntimeChange.UNCONFIRMED)
    }

    val diskFailure = IllegalStateException("catalog rename")
    val lostReply = IllegalStateException("Binder reply")
    val revoked = IllegalStateException("epoch changed")

    fun transaction(
        change: RuntimeChange,
        expected: RuntimeResult,
        steps: List<String>,
        applyError: Exception? = null,
        publishError: Exception? = null,
        failRecovery: Boolean = false,
        failRestore: Boolean = false,
    ) {
        val calls = mutableListOf<String>()
        val result = commitRuntime(
            apply = {
                calls += "apply"
                if (applyError != null) throw applyError
                change
            },
            publish = {
                calls += "publish"
                if (publishError != null) throw publishError
            },
            recoverCatalog = {
                calls += "recover disk"
                if (failRecovery) error("unrecoverable catalog")
            },
            restoreEngine = {
                calls += "restore engine"
                if (failRestore) error("unrecoverable engine")
            },
        )
        check(result == expected) { "$change yielded $result, expected $expected" }
        check(calls == steps) { "$change executed $calls, expected $steps" }
    }

    transaction(RuntimeChange.APPLIED, RuntimeResult.Published, listOf("apply", "publish"))
    transaction(RuntimeChange.UNCHANGED, RuntimeResult.Published, listOf("apply", "publish"))
    // Go already restored or explicitly failed to restore. Never blindly apply again.
    transaction(RuntimeChange.REJECTED, RuntimeResult.Rejected, listOf("apply"))
    transaction(RuntimeChange.UNCONFIRMED, RuntimeResult.Unconfirmed, listOf("apply"))
    transaction(
        RuntimeChange.UNCHANGED, RuntimeResult.Restored(diskFailure),
        listOf("apply", "publish", "recover disk"), publishError = diskFailure,
    )
    for (failure in listOf(diskFailure, revoked)) {
        transaction(
            RuntimeChange.APPLIED, RuntimeResult.Restored(failure),
            listOf("apply", "publish", "recover disk", "restore engine"), publishError = failure,
        )
    }
    transaction(
        RuntimeChange.APPLIED, RuntimeResult.Restored(lostReply),
        listOf("apply", "restore engine"), applyError = lostReply,
    )
    transaction(
        RuntimeChange.APPLIED, RuntimeResult.Unconfirmed,
        listOf("apply", "restore engine"), applyError = lostReply, failRestore = true,
    )
    transaction(
        RuntimeChange.APPLIED, RuntimeResult.Unconfirmed,
        listOf("apply", "publish", "recover disk"), publishError = diskFailure, failRecovery = true,
    )
    transaction(
        RuntimeChange.APPLIED, RuntimeResult.Unconfirmed,
        listOf("apply", "publish", "recover disk", "restore engine"),
        publishError = diskFailure, failRestore = true,
    )
}
