package com.wangzan101.mika.woowbot

/** Only bind an environment returned with a complete, unambiguous pairing session.
 * Failure leaves the consumed credential available for storage, without an environment binding. */
internal object BotPairingIdentity {
    private const val LIMIT = 64 * 1024
    private fun parse(bytes: ByteArray): Map<*, *>? = runCatching {
        BotNativeIdentityJson.parse(bytes, LIMIT) as? Map<*, *>
    }.getOrNull()
    private fun validId(value: Any?): Boolean = value is String && value.length in 1..256 &&
        value.none { it.isWhitespace() || it.isISOControl() }
    private fun validSession(session: Map<*, *>, environment: String): Boolean {
        val scopes = session["scopes"] as? List<*> ?: return false
        if (!validId(session["id"]) || scopes.isEmpty() || scopes.size > 16 ||
            scopes.any { it !is String || it !in setOf("client", "admin") } ||
            scopes.distinct().size != scopes.size || "client" !in scopes ||
            (session["expiresAt"] as? Long)?.let { it > 0 } != true) return false
        return !session.containsKey("environmentId") || session["environmentId"] == environment
    }
    fun environment(response: ByteArray, token: String, sessionJson: String): String? {
        val obj = parse(response) ?: return null
        if (obj["token"] != token || sessionJson.length > LIMIT ||
            obj["session"] != parse(sessionJson.toByteArray(Charsets.UTF_8))) return null
        val descriptor = obj["environment"] as? Map<*, *> ?: return null
        val environment = descriptor["environmentId"] as? String ?: return null
        if (!validId(environment)) return null
        val session = obj["session"] as? Map<*, *> ?: return null
        return environment.takeIf { validSession(session, it) }
    }
    fun validStoredSession(sessionJson: String, environment: String): Boolean {
        if (!validId(environment) || sessionJson.length > LIMIT) return false
        val session = parse(sessionJson.toByteArray(Charsets.UTF_8)) ?: return false
        return validSession(session, environment)
    }
}
