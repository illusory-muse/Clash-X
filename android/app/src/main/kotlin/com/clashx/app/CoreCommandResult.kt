package com.clashx.app

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import io.flutter.plugin.common.MethodChannel

/** A service intent being accepted does not mean its queued native work is done. */
internal class CoreCommandResult(private val result: MethodChannel.Result) :
    ResultReceiver(Handler(Looper.getMainLooper())) {
    override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
        if (resultCode == OK) {
            result.success(true)
        } else {
            result.error("core_command_failed", resultData?.getString(ERROR), null)
        }
    }

    companion object {
        const val EXTRA = "com.clashx.app.COMMAND_RESULT"
        private const val OK = 0
        private const val ERROR = "error"

        fun complete(receiver: ResultReceiver?, error: String? = null) {
            if (error == null) {
                receiver?.send(OK, null)
            } else {
                receiver?.send(1, Bundle().apply { putString(ERROR, error) })
            }
        }
    }
}
