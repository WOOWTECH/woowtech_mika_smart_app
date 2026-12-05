package com.wangzan101.mika.woowbot

/** UI-thread document routing, NOT a renderer trust/gesture proof. Native consent authorizes sharing. */
internal class BotWebShareSession(private val view: Any, private val origin: String) {
    private var challenge: String? = null
    private var proxy: Any? = null
    var generation = 0L
        private set
    fun invalidate() { generation++; challenge = null; proxy = null }
    fun challenge(value: String) { invalidate(); challenge = value }
    fun bind(actualView: Any, actualOrigin: String, main: Boolean, actualProxy: Any, value: String): Boolean {
        if (!source(actualView, actualOrigin, main) || value != challenge || proxy != null) return false
        proxy = actualProxy
        return true
    }
    fun accepts(actualView: Any, actualOrigin: String, main: Boolean, actualProxy: Any, value: String): Boolean =
        source(actualView, actualOrigin, main) && challenge != null && value == challenge && proxy === actualProxy
    private fun source(actualView: Any, actualOrigin: String, main: Boolean) = actualView === view && main &&
        runCatching { BotOrigin.parse(actualOrigin).value == origin }.getOrDefault(false)
}
