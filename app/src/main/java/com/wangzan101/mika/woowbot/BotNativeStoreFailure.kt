package com.wangzan101.mika.woowbot

internal enum class NativeStoreFailure { RECOVERY, UNKNOWN, CAPACITY, OTHER }

internal fun nativeStoreFailure(failure: Throwable): NativeStoreFailure = when (failure) {
    is BotNativeStoreRecoveryRequired -> NativeStoreFailure.RECOVERY
    is BotNativeStoreOutcomeUnknown -> NativeStoreFailure.UNKNOWN
    is BotNativeStoreCapacityExceeded -> NativeStoreFailure.CAPACITY
    else -> NativeStoreFailure.OTHER
}

internal fun nativeStoreNeedsRefresh(failure: Throwable): Boolean =
    nativeStoreFailure(failure) == NativeStoreFailure.RECOVERY || nativeStoreFailure(failure) == NativeStoreFailure.UNKNOWN

/** Read local state only: this does not contact the server or resolve a pairing outcome. */
internal fun BotNativeStore.refreshLocalAfterUnknown(): Result<List<BotNativeConnection>> = runCatching { allForPairingEntry() }
