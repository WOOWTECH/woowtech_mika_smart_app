package android.app

import java.util.concurrent.Executor

class KeyguardManager(val isDeviceSecure: Boolean)
open class Activity {
    var isFinishing = false
    var isDestroyed = false
    var secure = true
    var failService = false
    val mainExecutor = Executor { it.run() }
    @Suppress("UNCHECKED_CAST")
    fun <T> getSystemService(type: Class<T>): T? {
        if (failService) throw IllegalStateException("synthetic service failure")
        return if (type == KeyguardManager::class.java) KeyguardManager(secure) as T else null
    }
}
