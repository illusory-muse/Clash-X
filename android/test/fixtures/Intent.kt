package android.content

/** Host-only stand-ins for the Android APIs used by CoreCommandResult. */
class ComponentName

class Intent(context: Context, cls: Class<*>) {
    var action: String? = null
        private set
    private val extras = mutableMapOf<String, String>()

    fun setAction(action: String): Intent = apply { this.action = action }
    fun putExtra(name: String, value: String): Intent = apply { extras[name] = value }
    fun getStringExtra(name: String): String? = extras[name]
}
