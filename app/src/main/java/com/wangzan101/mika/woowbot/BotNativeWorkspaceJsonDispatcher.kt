package com.wangzan101.mika.woowbot

import android.webkit.WebView
import java.lang.ref.WeakReference
import java.net.URLDecoder
import java.util.Base64
import java.util.WeakHashMap
import java.util.concurrent.Executor
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/**
 * Native-only input, supplied only after independent server profile AND session verification.
 * This type checks structure and policy equality; it does not perform or prove verification.
 * Never construct it from renderer claims, a hello message or a successful HTTP status alone.
 */
internal class BotNativeWorkspaceVerifiedSession(
    val binding: BotNativeWorkspaceGate.Binding,
    internal val bearer: String,
    internal val verifiedPolicy: String,
) : BotNativeWorkspaceSessionRetirement {
    private class BoundContext(val view: WeakReference<WebView>, val context: String,
        var ingress: WeakReference<BotNativeWorkspaceIngressCandidate>? = null)
    private val lock = Any()
    private val contexts = WeakHashMap<BotNativeWorkspaceGate, BoundContext>()
    private val terminalIngress = WeakHashMap<BotNativeWorkspaceGate, WeakReference<BotNativeWorkspaceIngressCandidate>>()
    private val pendingSseAttachments = LinkedHashSet<CompletableFuture<Void>>()
    private var sseAttachmentFailure: Throwable? = null
    private var transferOwner: BotNativeWorkspaceTransferJointOwner? = null
    private var retirement: CompletableFuture<Void>? = null
    private var ended = false
    private var cancellationFailed = false
    private var terminalScheduleFailed = false
    init {
        require(binding.enabled && binding.serviceId.isNotBlank() && binding.profileId.isNotBlank() &&
            binding.environmentId.isNotBlank() && binding.sessionId.isNotBlank())
        require(BotOrigin.parse(binding.origin).value == binding.origin && binding.origin.startsWith("https://"))
        require(verifiedPolicy == BotNativeWorkspaceRoutes.POLICY)
        require(bearer.isNotBlank() && bearer.none { it.isISOControl() })
        require(!binding.origin.contains(bearer) && !binding.origin.contains(binding.sessionId))
    }
    internal fun attach(gate: BotNativeWorkspaceGate, view: WebView, context: String): Boolean = synchronized(lock) {
        // A shared candidate gate must not acquire an unguarded legacy callback.
        if (ended || gate.sharesBoundary(lock)) false else { contexts[gate] = BoundContext(WeakReference(view), context); true }
    }
    internal fun isActive(): Boolean = synchronized(lock) { !ended }
    /** One bounded transfer owner per verified session; no resource work under this lock. */
    internal fun registerTransferOwner(owner: BotNativeWorkspaceTransferJointOwner): Boolean = synchronized(lock) {
        if (ended || transferOwner != null) false else { transferOwner = owner; true }
    }
    internal fun gateCandidate(): BotNativeWorkspaceGate = BotNativeWorkspaceGate(lock)
    internal fun ownsBoundary(gate: BotNativeWorkspaceGate, lifecycle: BotNativeWorkspaceLifecycleCandidate,
        identity: BotNativeWorkspaceLifecycleCandidate.Identity): Boolean =
        gate.sharesBoundary(lock) && lifecycle.sharesBoundary(lock) && lifecycle.isBoundTo(identity)
    /** Track construction through attachment or cleanup, before retirement can take its snapshot. */
    internal fun beginSseAttachment(): CompletableFuture<Void>? = synchronized(lock) {
        if (ended || pendingSseAttachments.size >= MAX_PENDING_SSE_ATTACHMENTS) null
        else CompletableFuture<Void>().also { pendingSseAttachments.add(it) }
    }
    internal fun finishSseAttachment(ticket: CompletableFuture<Void>, cleanup: CompletionStage<Void>) {
        cleanup.whenComplete { _, failure ->
            synchronized(lock) {
                check(pendingSseAttachments.remove(ticket))
                if (failure != null) {
                    cancellationFailed = true
                    if (sseAttachmentFailure == null) sseAttachmentFailure = failure
                }
            }
            if (failure == null) ticket.complete(null) else ticket.completeExceptionally(failure)
        }
    }
    // Gate resource attachment and session ownership commit under the same owner boundary.
    internal fun attachIngress(gate: BotNativeWorkspaceGate, view: WebView, context: String, generation: Long,
        lifecycle: BotNativeWorkspaceLifecycleCandidate, ingress: BotNativeWorkspaceIngressCandidate,
        resource: (() -> CompletionStage<Void>)? = null): Boolean = synchronized(lock) {
        if (ended || !gate.sharesBoundary(lock) || !ingress.usesLifecycle(lifecycle) ||
            !ingress.sharesBoundary(lock, view, binding.origin, generation) ||
            !gate.isTrusted(view, binding.origin, true, binding, context, lifecycle::allowsStartUnderBoundary) ||
            (resource != null && !gate.attachAsyncResource(view, binding, context, lifecycle::allowsStartUnderBoundary, resource))) false
        else { contexts[gate] = BoundContext(WeakReference(view), context, WeakReference(ingress)); true }
    }
    /** Attach only to an already-registered exact document and the session's sole transfer owner. */
    internal fun attachTransferResource(owner: BotNativeWorkspaceTransferJointOwner, gate: BotNativeWorkspaceGate,
        view: WebView, context: String, generation: Long, lifecycle: BotNativeWorkspaceLifecycleCandidate,
        ingress: BotNativeWorkspaceIngressCandidate, resource: () -> CompletionStage<Void>): Boolean = synchronized(lock) {
        val bound = contexts[gate]
        if (ended || transferOwner !== owner || bound == null || bound.view.get() !== view || bound.context != context ||
            bound.ingress?.get() !== ingress || !gate.sharesBoundary(lock) || !ingress.usesLifecycle(lifecycle) ||
            !ingress.sharesBoundary(lock, view, binding.origin, generation)) false
        else gate.attachAsyncTransferResource(view, binding, context, lifecycle::allowsStartUnderBoundary, resource)
    }
    /** Candidate only: document provenance and owner retirement still require independent proof. */
    internal fun lifecycleCandidate(identity: BotNativeWorkspaceLifecycleCandidate.Identity,
        clock: BotNativeWorkspaceLifecycleCandidate.Clock): BotNativeWorkspaceLifecycleCandidate {
        require(identity.mainFrame && identity.origin == binding.origin)
        return BotNativeWorkspaceLifecycleCandidate(identity, clock, boundaryLock = lock, sessionActive = { !ended })
    }
    /** Called inside a gate lock; the operation must be prompt and must not reenter another gate. */
    override fun runIfActive(block: () -> Unit): Boolean = synchronized(lock) {
        if (ended) false else { block(); true }
    }
    override fun markEnded() { synchronized(lock) { ended = true } }
    override fun invalidateBoundContexts() { invalidateBoundContextsAsync() }
    override fun invalidateBoundContextsAsync(): CompletionStage<Void> = invalidateContexts(null)
    override fun invalidateBoundContextsAsync(initiatingGate: BotNativeWorkspaceGate): CompletionStage<Void> =
        invalidateContexts(initiatingGate)
    private fun invalidateContexts(initiatingGate: BotNativeWorkspaceGate?): CompletionStage<Void> {
        val result: CompletableFuture<Void>
        val attachments: List<CompletableFuture<Void>>
        val transfer: BotNativeWorkspaceTransferJointOwner?
        val bound = synchronized(lock) {
            retirement?.let { return it }
            ended = true
            result = CompletableFuture<Void>().also { retirement = it }
            transfer = transferOwner
            attachments = pendingSseAttachments.toList() + listOfNotNull(sseAttachmentFailure?.let { error ->
                CompletableFuture<Void>().also { it.completeExceptionally(error) }
            })
            // A lost weak view must not discard this gate's pending or failed history.
            contexts.map { (gate, value) -> Triple(gate, value.view.get(), value) }
                .also { items ->
                    items.filter { it.first === initiatingGate }.forEach { (gate, _, value) ->
                        value.ingress?.let { terminalIngress[gate] = it }
                    }
                    contexts.clear()
                }
        }
        val futures = bound.map { (gate, view, value) ->
            val exact = view?.let { gate.invalidateIfCurrent(it, binding, value.context).toCompletableFuture() }
                ?: CompletableFuture.completedFuture(null)
            val previous = gate.retirementsForBinding(binding).toCompletableFuture()
            CompletableFuture.allOf(exact, previous).whenComplete { _, failure ->
                if (failure != null) onCancellationFailure(failure)
                if (view != null && gate !== initiatingGate) value.ingress?.get()?.sessionEnded()
            }.toCompletableFuture()
        }
        val transferCleanup = try { transfer?.retire()?.toCompletableFuture() }
            catch (failure: Throwable) { CompletableFuture<Void>().also { it.completeExceptionally(failure) } }
        transferCleanup?.whenComplete { _, failure -> if (failure != null) onCancellationFailure(failure) }
        CompletableFuture.allOf(*(futures + attachments + listOfNotNull(transferCleanup)).toTypedArray()).whenComplete { _, failure ->
            if (failure == null) result.complete(null) else result.completeExceptionally(failure)
        }
        return result
    }
    override fun afterSessionTerminal(initiatingGate: BotNativeWorkspaceGate) {
        val ingress = synchronized(lock) { terminalIngress.remove(initiatingGate)?.get() }
        ingress?.sessionEnded()
    }
    override fun onCancellationFailure(failure: Throwable) { synchronized(lock) { cancellationFailed = true } }
    internal fun hadCancellationFailure(): Boolean = synchronized(lock) { cancellationFailed }
    override fun onTerminalScheduleFailure() { synchronized(lock) { terminalScheduleFailed = true } }
    internal fun hadTerminalScheduleFailure(): Boolean = synchronized(lock) { terminalScheduleFailed }
    override fun toString() = "BotNativeWorkspaceVerifiedSession([redacted])"
    companion object { private const val MAX_PENDING_SSE_ATTACHMENTS = 34 }
}

/** Candidate dispatcher; SSE is explicit opt-in. Caller owns verification and lifecycle. No product registration. */
internal class BotNativeWorkspaceJsonDispatcher(
    private val verified: BotNativeWorkspaceVerifiedSession,
    private val client: okhttp3.OkHttpClient = okhttp3.OkHttpClient(),
) {
    private val http = BotNativeWorkspaceHttp(verified.binding.origin, verified.bearer, client)
    private val secrets = listOf(verified.bearer, verified.binding.sessionId)

    /** Bind the dispatcher and the gate to the same independently verified native session. */
    fun callback(view: WebView, gate: BotNativeWorkspaceGate, context: String, generation: Long,
        currentGeneration: () -> Long, selected: () -> BotNativeWorkspaceGate.Binding?, executor: Executor,
    ): BotNativeWorkspaceWebMessageCallback {
        val binding = verified.binding
        require(gate.isTrusted(view, binding.origin, true, binding, context))
        require(!hasSecret(context))
        require(verified.attach(gate, view, context))
        return BotNativeWorkspaceWebMessageCallback(view, gate, context, generation, currentGeneration,
            { selected()?.takeIf { verified.isActive() && it == binding } }, executor, verified,
            { selected()?.takeIf { it == binding } }) { envelope -> prepare(envelope, context) }
    }

    /** Unwired candidate: gate, session and ingress must share this exact owner monitor. */
    fun callbackForIngress(view: WebView, gate: BotNativeWorkspaceGate, context: String, generation: Long,
        lifecycle: BotNativeWorkspaceLifecycleCandidate, ingress: BotNativeWorkspaceIngressCandidate, currentGeneration: () -> Long,
        selected: () -> BotNativeWorkspaceGate.Binding?, executor: Executor,
        beforeGateStartForTest: () -> Unit = {}, enableSseCandidate: Boolean = false,
        beforeSseDeferredStartForTest: () -> Unit = {}, afterSseDeferredStartForTest: () -> Unit = {},
        beforeSseReadDeliveryForTest: () -> Unit = {}, afterSseReadDeliveryForTest: () -> Unit = {},
        sseCleanupForTest: BotNativeWorkspaceCleanupExecutor? = null,
        afterSseCandidateForTest: () -> Unit = {}, beforeSseDocumentCloseForTest: () -> Unit = {}): BotNativeWorkspaceWebMessageCallback {
        val binding = verified.binding
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, generation)
        require(verified.ownsBoundary(gate, lifecycle, identity))
        require(gate.isTrusted(view, binding.origin, true, binding, context, lifecycle::allowsStartUnderBoundary))
        require(!hasSecret(context))
        val attachment = if (enableSseCandidate) requireNotNull(verified.beginSseAttachment()) { "SSE attachment unavailable" } else null
        var created: BotNativeWorkspaceSseDispatcherCandidate? = null
        val sse = try {
            val candidate = if (enableSseCandidate) {
                BotNativeWorkspaceSseDispatcherCandidate(verified, gate, lifecycle, identity, context, currentGeneration, selected, client,
                    beforeSseDeferredStartForTest, afterSseDeferredStartForTest, beforeSseReadDeliveryForTest, afterSseReadDeliveryForTest,
                    sseCleanupForTest ?: BotNativeWorkspaceSseDispatcherCandidate.sharedCleanup, beforeSseDocumentCloseForTest)
            } else null
            created = candidate
            if (candidate != null) afterSseCandidateForTest()
            if (!verified.attachIngress(gate, view, context, generation, lifecycle, ingress, candidate?.let { it::closeAsync }))
                throw IllegalArgumentException("SSE or JSON context retired during attachment")
            attachment?.let { verified.finishSseAttachment(it, CompletableFuture.completedFuture(null)) }
            candidate
        } catch (error: Throwable) {
            attachment?.let { ticket ->
                val cleanup: CompletionStage<Void> = try { created?.closeAsync() ?: CompletableFuture<Void>().also { it.complete(null) } }
                catch (failure: Throwable) { CompletableFuture<Void>().also { it.completeExceptionally(failure) } }
                verified.finishSseAttachment(ticket, cleanup)
            }
            throw error
        }
        return BotNativeWorkspaceWebMessageCallback(view, gate, context, generation, currentGeneration,
            { selected()?.takeIf { verified.isActive() && it == binding } }, executor, verified,
            { selected()?.takeIf { it == binding } }, lifecycle::allowsStartUnderBoundary, beforeGateStartForTest,
            ingress::replyScheduleFailed) { envelope ->
            val op = (envelope["op"] as? JsonPrimitive)?.takeIf { it.isString }?.content
            if (sse != null && op in setOf("events.open", "events.read", "events.close")) sse.prepare(envelope)
            else prepare(envelope, context)
        }
    }

    /** Constructs an unexecuted OkHttp call only; no I/O, scheduling, or external resources. */
    private fun prepare(envelope: JsonObject, context: String): BotNativeWorkspacePreparedOperation {
        val id = (envelope["id"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: ""
        val pending = try {
            if ((envelope["op"] as? JsonPrimitive)?.takeIf { it.isString }?.content != "request")
                throw BotNativeWorkspaceHttp.Failure("UNSUPPORTED_OPERATION")
            val args = envelope["args"] as? JsonObject ?: throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            if (args.keys.any { it !in ARG_KEYS }) throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            fun string(name: String): String = (args[name] as? JsonPrimitive)?.takeIf { it.isString }?.content
                ?: throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            val method = string("method"); val path = string("path")
            val decodedPath = runCatching { URLDecoder.decode(path, "UTF-8") }.getOrNull()
                ?: throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            if (hasSecret(path) || hasSecret(decodedPath)) throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            val headersObject = args["headers"] as? JsonObject ?: throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            val headers = headersObject.mapValues { (_, value) ->
                (value as? JsonPrimitive)?.takeIf { it.isString }?.content ?: throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
            }
            val body = if ("bodyBase64" in args) {
                val encoded = string("bodyBase64")
                if (encoded.length > MAX_ENCODED_REQUEST) throw BotNativeWorkspaceHttp.Failure("TOO_LARGE")
                val bytes = try { Base64.getDecoder().decode(encoded) } catch (_: IllegalArgumentException) {
                    throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
                }
                if (Base64.getEncoder().encodeToString(bytes) != encoded) throw BotNativeWorkspaceHttp.Failure("INVALID_REQUEST")
                bytes
            } else null
            http.prepare(verified.verifiedPolicy, method, path, headers, body)
        } catch (error: BotNativeWorkspaceHttp.Failure) {
            return errorOperation(id, context, error.code)
        } catch (_: Exception) {
            return errorOperation(id, context, "INVALID_REQUEST")
        }
        return object : BotNativeWorkspacePreparedOperation {
            private val callbacks = StartCallbacks()
            private val cancellation = AtomicBoolean(false)
            private var cancelAfterStart = false // start and afterStart run on the same caller thread
            private fun cancelOnce() { if (cancellation.compareAndSet(false, true)) pending.cancel() }
            override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                val started = verified.runIfActive { pending.enqueue { result ->
                    callbacks.deliver {
                        if (result.exceptionOrNull() is BotNativeWorkspaceHttp.UpstreamUnauthorized) {
                            onUpstreamUnauthorized()
                        } else {
                            val reply = try {
                                result.fold(onSuccess = { response -> responseEnvelope(id, context, response) },
                                    onFailure = { error -> errorEnvelope(id, context, (error as? BotNativeWorkspaceHttp.Failure)?.code ?: "NETWORK_FAILURE") })
                            } catch (_: Exception) { errorEnvelope(id, context, "INVALID_RESPONSE") }
                              catch (_: StackOverflowError) { errorEnvelope(id, context, "INVALID_RESPONSE") }
                            complete(reply)
                        }
                    }
                } }
                if (!started) cancelAfterStart = true
            }
            override fun afterStart() {
                try { if (cancelAfterStart) { cancelAfterStart = false; cancelOnce() } }
                finally { callbacks.release() }
            }
            override fun cancel() = cancelOnce()
        }
    }

    /** One completion slot; actions never run under the start or session boundary. */
    private class StartCallbacks {
        private val lock = Any()
        private var released = false
        private var received = false
        private var pending: (() -> Unit)? = null
        fun deliver(action: () -> Unit) {
            val now = synchronized(lock) {
                if (received) false else {
                    received = true
                    if (!released) pending = action
                    released
                }
            }
            if (now) action()
        }
        fun release() {
            val action = synchronized(lock) { released = true; pending.also { pending = null } }
            action?.invoke()
        }
    }

    private fun errorOperation(id: String, context: String, code: String) =
        BotNativeWorkspacePreparedRejection(errorEnvelope(id, context, code))

    private fun responseEnvelope(id: String, context: String, response: BotNativeWorkspaceHttp.Response): String {
        if (response.status !in 200..599 || response.headers.any { hasSecret(it.key) || hasSecret(it.value) })
            return errorEnvelope(id, context, "INVALID_RESPONSE")
        if (response.body.isNotEmpty()) {
            val text = response.body.toString(Charsets.UTF_8)
            if (hasSecret(text) || containsSecret(Json.parseToJsonElement(text))) return errorEnvelope(id, context, "INVALID_RESPONSE")
        }
        return buildJsonObject {
            put("v", 1); put("id", id); put("context", context); put("ok", true)
            put("result", buildJsonObject {
                put("status", response.status)
                put("headers", buildJsonObject { response.headers.forEach { (name, value) -> put(name, value) } })
                put("bodyBase64", Base64.getEncoder().encodeToString(response.body))
            })
        }.toString()
    }

    private fun containsSecret(element: JsonElement): Boolean {
        val remaining = ArrayDeque<JsonElement>(); remaining.add(element)
        while (remaining.isNotEmpty()) when (val item = remaining.removeLast()) {
            is JsonObject -> item.forEach { (key, value) -> if (hasSecret(key)) return true else remaining.add(value) }
            is JsonArray -> item.forEach { remaining.add(it) }
            is JsonPrimitive -> if (item.isString && hasSecret(item.content)) return true
        }
        return false
    }
    private fun hasSecret(text: String) = secrets.any { text.contains(it) }
    private fun errorEnvelope(id: String, context: String, code: String) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", false)
        put("error", buildJsonObject { put("code", code); put("retryable", false) })
    }.toString()

    companion object {
        private val ARG_KEYS = setOf("method", "path", "headers", "bodyBase64")
        private const val MAX_ENCODED_REQUEST = 4 * ((1024 * 1024 + 2) / 3)
    }
}
