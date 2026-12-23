package android.util

object Log {
    fun w(tag: String, message: String) = System.err.println("$tag $message")
}
