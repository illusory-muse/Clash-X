package android.content

/** Host-only stand-in for the Android APIs used by VpnPlan/CoreCommandResult. */
class Context(var contentResolver: Int) {
    companion object { const val MODE_PRIVATE = 0 }
    val preferences = Preferences()
    val startedIntents = mutableListOf<Intent>()
    var refuseForeground = false

    fun startForegroundService(intent: Intent): ComponentName {
        if (refuseForeground) throw IllegalStateException("background FGS refused")
        startedIntents += intent
        return ComponentName()
    }

    fun startService(intent: Intent): ComponentName {
        startedIntents += intent
        return ComponentName()
    }

    fun getSharedPreferences(name: String, mode: Int): Preferences {
        check(name == "vpn_plan" && mode == MODE_PRIVATE)
        return preferences
    }

    fun deleteSharedPreferences(name: String): Boolean {
        check(name == "vpn_plan")
        preferences.clear()
        return true
    }
}

class Preferences {
    private var memory = emptyMap<String, Any>()
    var disk = emptyMap<String, Any>()
        private set
    var writable = true
    var duringCommit: (() -> Unit)? = null

    fun reload() {
        memory = disk
    }

    fun clear() {
        memory = emptyMap()
        disk = emptyMap()
    }
    fun contains(key: String) = memory.containsKey(key)
    fun getBoolean(key: String, default: Boolean) = memory[key] as Boolean? ?: default
    fun getInt(key: String, default: Int) = memory[key] as Int? ?: default
    fun getString(key: String, default: String?) = memory[key] as String? ?: default
    @Suppress("UNCHECKED_CAST")
    fun getStringSet(key: String, default: Set<String>?) = memory[key] as Set<String>? ?: default

    fun edit() = Editor()

    inner class Editor {
        private val values = memory.toMutableMap()
        fun clear() = apply { values.clear() }
        fun putBoolean(key: String, value: Boolean) = apply { values[key] = value }
        fun putInt(key: String, value: Int) = apply { values[key] = value }
        fun putString(key: String, value: String) = apply { values[key] = value }
        fun putStringSet(key: String, value: Set<String>) = apply { values[key] = value }

        fun commit(): Boolean {
            // SharedPreferencesImpl updates its memory map before the disk write.
            val changed = values != memory
            memory = values.toMap()
            duringCommit?.invoke()
            if (changed && writable) disk = memory
            return writable
        }
    }
}
