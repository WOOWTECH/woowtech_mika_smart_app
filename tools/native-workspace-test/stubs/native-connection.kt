package com.wangzan101.mika.woowbot

/** JVM harness shape only; Android uses BotNativeStore's encrypted record. */
internal data class BotNativeConnection(val id: String, val origin: String, val token: String,
    val session: String, val environmentId: String? = null, val retired: Boolean = false, val verified: Boolean = false,
    val environmentFromPairing: Boolean = false)
