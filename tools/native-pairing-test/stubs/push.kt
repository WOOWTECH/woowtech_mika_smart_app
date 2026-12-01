package com.wangzan101.mika.woowbot.push
import com.wangzan101.mika.core.woowbot.push.*
import kotlinx.coroutines.flow.MutableStateFlow
internal interface CookiePushConnections {
    val discovery: MutableStateFlow<Map<String, BotPushDiscovery>>
    val api: BotPushDeviceApi
    fun bindings(): Set<BotPushBinding>
    fun hasSession(binding: BotPushBinding): Boolean
    fun valid(): Boolean
    suspend fun prepare()
}
enum class BotPushDiscovery { CHECKING, READY, SIGN_IN_REQUIRED, IDENTITY_CHANGED, SERVER_NOT_READY, UNAVAILABLE }
object BotPushRuntime { val epoch = java.util.concurrent.atomic.AtomicLong() }
