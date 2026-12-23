package android.provider

object Settings {
    object Global {
        const val BOOT_COUNT = "boot_count"
        fun getInt(resolver: Int, name: String, fallback: Int) = if (name == BOOT_COUNT) resolver else fallback
    }
}
