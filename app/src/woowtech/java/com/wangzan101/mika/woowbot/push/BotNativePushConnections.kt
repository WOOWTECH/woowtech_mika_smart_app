package com.wangzan101.mika.woowbot.push

import com.wangzan101.mika.core.woowbot.push.*
import com.wangzan101.mika.woowbot.BotNativeApi
import com.wangzan101.mika.woowbot.BotNativeConnection
import com.wangzan101.mika.woowbot.BotNativeStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.util.concurrent.ConcurrentHashMap

internal interface NativePushStore {
    fun all(): List<BotNativeConnection>
    fun retired(): List<BotNativeConnection>
    fun pinEnvironment(captured: BotNativeConnection, environment: String): BotNativeConnection?
    fun forgetRetired(id: String)
}

internal class NativePushStoreAdapter(private val store: BotNativeStore) : NativePushStore {
    override fun all() = store.all()
    override fun retired() = store.retired()
    override fun pinEnvironment(captured: BotNativeConnection, environment: String) = store.pinEnvironment(captured, environment)
    override fun forgetRetired(id: String) { store.forgetRetired(id) }
}

/** Native sessions are isolated from browser profiles; only identity hashes enter the push ledger. */
internal class BotNativePushConnections(
    private val store: NativePushStore,
    private val pending: () -> Set<BotPushBinding>,
    transport: BotNativePushTransport = BotNativePushOkHttpTransport(),
    private val logout: suspend (BotNativeConnection) -> Unit = { entry -> withContext(Dispatchers.IO) { BotNativeApi(entry).logout() } },
) {
    private val sessions = ConcurrentHashMap<BotPushBinding, BotNativePushCredentials>()
    @Volatile private var eligible = emptySet<BotPushBinding>()
    @Volatile private var unresolved = emptySet<BotPushBinding>()
    @Volatile private var epoch = -1L
    val discovery = kotlinx.coroutines.flow.MutableStateFlow<Map<String, BotPushDiscovery>>(emptyMap())
    val api = BotNativePushHttpApi(transport, { sessions[it] }, ::current) { valid() }
    fun hasSession(binding: BotPushBinding) = sessions.containsKey(binding)
    fun unresolvedBindings() = unresolved
    fun valid() = epoch == BotPushRuntime.epoch.get()
    fun bindings(): Set<BotPushBinding> {
        if (!valid()) return emptySet()
        val active = runCatching { store.all().associateBy { it.id } }.getOrDefault(emptyMap())
        return eligible.filterTo(mutableSetOf()) { binding ->
            val c = sessions[binding] ?: return@filterTo false
            active[binding.serviceId]?.let { matches(it, c) } == true
        }
    }
    private fun matches(entry: BotNativeConnection, c: BotNativePushCredentials) = !entry.retired &&
        entry.id == c.serviceId && entry.origin == c.origin && entry.token == c.accessToken &&
        entry.environmentId == c.environmentId && sessionId(entry) == c.sessionId
    private suspend fun current(c: BotNativePushCredentials) = withContext(Dispatchers.IO) {
        valid() && runCatching { store.all().any { matches(it, c) } }.getOrDefault(false)
    }
    private fun sessionId(entry: BotNativeConnection): String? = runCatching {
        Json.parseToJsonElement(entry.session).jsonObject["id"]?.jsonPrimitive?.contentOrNull
    }.getOrNull()
    /** Re-authenticate the captured session/environment immediately before opening a native tap. */
    suspend fun verifyTap(serviceId: String, identity: String): BotNativeTapStatus {
        return try {
            val entry = withContext(Dispatchers.IO) { store.all().singleOrNull { it.id == serviceId } } ?: return BotNativeTapStatus.REJECT
            val id = sessionId(entry) ?: return BotNativeTapStatus.RETRY
            val environment = entry.environmentId ?: return BotNativeTapStatus.RETRY
            val c = api.identify(entry.id, entry.origin, entry.token, id, environment)
            if (!BotNativePushNavigation.identityMatches(identity, c.binding.authIdentity,
                    pending().singleOrNull { it.serviceId == serviceId }?.authIdentity)) return BotNativeTapStatus.REJECT
            if (!api.discover(c) || !current(c)) return BotNativeTapStatus.RETRY
            if (pending().singleOrNull { it.serviceId == serviceId } == c.binding) BotNativeTapStatus.VERIFIED else BotNativeTapStatus.REJECT
        } catch (e: CancellationException) { throw e }
        catch (_: BotPushStaleException) { BotNativeTapStatus.REJECT }
        catch (_: Exception) { BotNativeTapStatus.RETRY }
    }
    suspend fun prepare() {
        epoch = BotPushRuntime.epoch.get()
        eligible = emptySet()
        unresolved = emptySet()
        val entries = withContext(Dispatchers.IO) { store.all() }
        val next = mutableSetOf<BotPushBinding>()
        val reports = mutableMapOf<String, BotPushDiscovery>()
        val unresolvedNow = mutableSetOf<BotPushBinding>()
        val checked = coroutineScope {
            entries.map { entry -> async {
                val result = try {
                    val id = sessionId(entry) ?: throw BotPushNotReadyException()
                    val found = api.identify(entry.id, entry.origin, entry.token, id, entry.environmentId)
                    val pinned = withContext(Dispatchers.IO) { store.pinEnvironment(entry, found.environmentId) }
                        ?: throw BotPushStaleException()
                    if (!matches(pinned, found) || !current(found)) throw BotPushStaleException()
                    val ready = api.discover(found)
                    if (!current(found)) throw BotPushStaleException()
                    found to if (ready) BotPushDiscovery.READY else BotPushDiscovery.SERVER_NOT_READY
                } catch (e: CancellationException) { throw e }
                catch (_: BotPushStaleException) { null to BotPushDiscovery.IDENTITY_CHANGED }
                catch (_: BotPushNotReadyException) { null to BotPushDiscovery.SERVER_NOT_READY }
                catch (_: Exception) { null to BotPushDiscovery.UNAVAILABLE }
                entry to result
            } }.map { it.await() }
        }
        for ((entry, result) in checked) {
            val (c, state) = result
            val hasRegistration = pending().any { it.serviceId == entry.id }
            reports[entry.id] = state
            if (c == null) {
                if (hasRegistration) unresolvedNow.addAll(pending().filter { it.serviceId == entry.id })
                continue
            }
            sessions[c.binding] = c
            if (state == BotPushDiscovery.READY) next.add(c.binding)
            else if (hasRegistration) unresolvedNow.addAll(pending().filter { it.serviceId == entry.id })
        }
        discovery.value = reports
        if (valid()) eligible = next
        unresolved = unresolvedNow
        sessions.keys.retainAll(pending() + next)
    }
    /** Retired tokens are encrypted and unavailable to normal app flows; retry until logout is acknowledged. */
    suspend fun cleanup(lifecycle: BotPushLifecycle): Boolean {
        var complete = true
        for (entry in withContext(Dispatchers.IO) { store.retired() }) {
            val recorded = pending().filterTo(mutableSetOf()) { it.serviceId == entry.id }
            val id = sessionId(entry)
            val c = if (id != null && entry.environmentId != null) runCatching {
                BotNativePushCredentials(entry.id, entry.origin, entry.token, id, entry.environmentId)
            }.getOrNull() else null
            val owned = recorded.filterTo(mutableSetOf()) { c != null && it == c.binding }
            val revoked = if (recorded.isEmpty()) true else if (c != null && owned == recorded) {
                sessions[c.binding] = c
                lifecycle.revokeBindings(setOf(c.binding))
            } else false
            // Keep the original Bearer session usable until every recorded device DELETE is acknowledged.
            if (!revoked) {
                complete = false
                continue
            }
            val loggedOut = try { logout(entry); true }
                catch (e: CancellationException) { throw e }
                catch (_: Exception) { false }
            if (loggedOut) {
                withContext(Dispatchers.IO) { store.forgetRetired(entry.id) }
                sessions.keys.removeAll(owned)
            } else complete = false
        }
        return complete
    }
}

internal class BotCombinedPushConnections(private val cookie: CookiePushConnections, private val native: BotNativePushConnections,
    private val pending: () -> Set<BotPushBinding>) {
    val discovery = kotlinx.coroutines.flow.MutableStateFlow<Map<String, BotPushDiscovery>>(emptyMap())
    @Volatile private var unresolved = emptySet<BotPushBinding>()
    fun unresolvedBindings() = unresolved
    val api = object : BotPushDeviceApi {
        override suspend fun register(binding: BotPushBinding, token: String) {
            if (binding in native.bindings()) native.api.register(binding, token) else cookie.api.register(binding, token)
        }
        override suspend fun revoke(binding: BotPushBinding) {
            // Native retired identities are not eligible, but their captured session remains resolvable for cleanup.
            if (native.hasSession(binding)) native.api.revoke(binding) else cookie.api.revoke(binding)
        }
    }
    fun bindings() = cookie.bindings() + native.bindings()
    fun valid() = cookie.valid() && native.valid()
    fun ready() = valid() && bindings().isNotEmpty()
    suspend fun prepare() {
        var cookieError: Exception? = null
        var nativeError = false
        try { cookie.prepare() } catch (e: CancellationException) { throw e } catch (e: Exception) { cookieError = e }
        try { native.prepare() } catch (e: CancellationException) { throw e } catch (_: Exception) { nativeError = true }
        discovery.value = cookie.discovery.value + native.discovery.value
        cookieError?.let { throw it }
        unresolved = if (nativeError) pending().filterNotTo(mutableSetOf()) { cookie.hasSession(it) }
            else native.unresolvedBindings()
        check(cookie.bindings().map { it.serviceId }.toSet().intersect(native.bindings().map { it.serviceId }.toSet()).isEmpty()) {
            "Service identity belongs to multiple authentication modes"
        }
    }
}
