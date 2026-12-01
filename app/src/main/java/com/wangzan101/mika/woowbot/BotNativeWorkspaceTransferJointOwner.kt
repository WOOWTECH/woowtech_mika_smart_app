package com.wangzan101.mika.woowbot

import android.webkit.WebView
import java.io.File
import java.util.IdentityHashMap
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient

private object WorkspaceJointCleanup {
    val executor = BotNativeWorkspaceCleanupExecutor()
}

/**
 * Isolated joint-owner experiment. Not a native document authenticator, WebView callback,
 * capability advertisement, or product integration. The caller must independently authenticate
 * and retire the native document before replacing it. This owner controls only its own documents.
 *
 * All file/network work and broker cancellation run outside [lock] and outside the caller. A
 * worker's claim and retirement are ordered under [lock]. Retirement also signals claimed calls
 * without waiting for cleanup. A call already past its last cancellation check may begin I/O after retirement;
 * retirement waits for it and its cleanup. It does not prove server rollback or file deletion.
 * The verified session owns one transfer owner and joins it on session retirement. This owner
 * does not itself invalidate separately attached WebView gates or the native credential store.
 */
internal class BotNativeWorkspaceTransferJointOwner(
    private val session: BotNativeWorkspaceVerifiedSession,
    private val client: OkHttpClient = OkHttpClient(),
    private val cleanup: BotNativeWorkspaceCleanupExecutor = WorkspaceJointCleanup.executor,
    workers: Int = 4,
    queued: Int = 32,
    private val afterChunkIo: (String) -> Unit = {},
    private val beforeDocumentConstructionForTest: () -> Unit = {},
    private val afterDocumentConstructionForTest: () -> Unit = {},
    private val beforeWorkerClaimForTest: () -> Unit = {},
    private val afterWorkerClaimForTest: (String) -> Unit = {},
    private val beforeBrokerForTest: (String) -> Unit = {},
    private val afterCallReturnedForTest: () -> Unit = {},
    private val afterCancelForTest: () -> Unit = {},
    private val afterCloseForTest: () -> Unit = {},
    private val deleteStagingForTest: (File) -> Boolean = { it.delete() },
    private val idleTimeoutMsForTest: Long = 60000,
    private val afterStagingFailureForTest: () -> Unit = {},
    private val afterFailureSignalForTest: () -> Unit = {},
    private val retryInExclusiveDirectory: Boolean = false,
    private val beforeRegistrationForTest: () -> Unit = {},
) {
    init { require(workers > 0 && queued > 0); require(session.isActive()) }
    private val lock = Any()
    private val executor = ThreadPoolExecutor(workers, workers, 0, TimeUnit.SECONDS,
        ArrayBlockingQueue(queued), { r -> Thread(r, "workspace-transfer-worker").apply { isDaemon = true } },
        ThreadPoolExecutor.AbortPolicy())
    private var stopped = false
    private var retirement: CompletableFuture<Void>? = null
    private var retirementInitiator: Operation? = null
    private val cleanupFailures = FailureLedger(MAX_SESSION_FAILURES) // owner lock
    // Reserve before any document can acquire resources, so retirement never depends on a
    // cleanup slot becoming free while other cleanup workers are blocked.
    private val sessionReservation = checkNotNull(cleanup.reserve()) { "cleanup capacity unavailable" }
    private val documents = LinkedHashMap<String, Document>()
    private val openings = LinkedHashMap<String, Opening>()
    private val calls = IdentityHashMap<BotNativeWorkspaceTransferDispatcher.Call, Operation>()
    private val currentWorker = ThreadLocal<Operation>()

    init {
        try {
            beforeRegistrationForTest()
            check(session.registerTransferOwner(this)) { "transfer owner unavailable" }
        } catch (error: Throwable) {
            sessionReservation.close()
            executor.shutdown()
            throw error
        }
    }

    internal fun isStoppedForTest(): Boolean = synchronized(lock) { stopped }

    private inner class Opening(val context: String, val reservation: BotNativeWorkspaceCleanupExecutor.Reservation,
        val signal: FailureSignal) {
        val result = CompletableFuture<Document>()
        // Includes closing a dispatcher created after retirement.
        val done = CompletableFuture<Void>()
    }

    private inner class OpeningStages(val result: CompletionStage<Document>, val done: CompletionStage<Void>)

    /**
     * Bind the retirement barrier before construction is scheduled. The gate and lifecycle
     * must already belong to this exact session/document; no product handler is installed.
     */
    fun openBoundDocument(view: WebView, gate: BotNativeWorkspaceGate, context: String, generation: Long,
        lifecycle: BotNativeWorkspaceLifecycleCandidate, ingress: BotNativeWorkspaceIngressCandidate,
        privateDirectory: File): CompletionStage<Document> {
        val resource = BoundOpening()
        if (!session.attachTransferResource(this, gate, view, context, generation, lifecycle, ingress, resource::retire))
            return failed(IllegalStateException("document unavailable"))
        try { resource.start(openDocumentTracked(context, privateDirectory, resource.cancelled)) }
        catch (error: Throwable) { resource.start(OpeningStages(failed(error), failed(error))) }
        return view(resource.result)
    }

    private inner class BoundOpening {
        val cancelled = AtomicBoolean(false)
        val result = CompletableFuture<Document>()
        private val setup = CompletableFuture<OpeningStages>()
        private val cleanupDone = CompletableFuture<Void>()
        fun start(stages: OpeningStages) {
            setup.complete(stages)
            stages.result.whenComplete { document, failure ->
                if (failure != null) result.completeExceptionally(failure)
                else if (cancelled.get()) result.completeExceptionally(IllegalStateException("document retired"))
                else result.complete(document)
            }
        }
        fun retire(): CompletionStage<Void> {
            if (cancelled.compareAndSet(false, true)) {
                setup.whenComplete { stages, setupFailure ->
                    if (setupFailure != null) complete(cleanupDone, setupFailure)
                    else stages.result.whenComplete { document, _ ->
                        val cleanupStage = if (document == null) stages.done else document.retire()
                        cleanupStage.whenComplete { _, error -> complete(cleanupDone, error) }
                    }
                }
            }
            return view(cleanupDone)
        }
    }

    /** Prompt admission; directory checks and dispatcher construction occur on an owned worker. */
    fun openDocument(context: String, privateDirectory: File): CompletionStage<Document> =
        openDocumentTracked(context, privateDirectory, AtomicBoolean(false)).result

    private fun openDocumentTracked(context: String, privateDirectory: File, retired: AtomicBoolean): OpeningStages {
        fun rejected(reason: String) = OpeningStages(failed(IllegalStateException(reason)), CompletableFuture.completedFuture(null))
        val reservation = cleanup.reserve() ?: return rejected("BUSY")
        val signalReservation = cleanup.reserve() ?: run { reservation.close(); return rejected("BUSY") }
        val opening = Opening(context, reservation, FailureSignal(signalReservation))
        synchronized(lock) {
            if (stopped || retired.get()) { reservation.close(); opening.signal.close(); return rejected("SESSION_ENDED") }
            if (context.isBlank() || context in documents || context in openings || documents.size + openings.size >= MAX_DOCUMENTS) {
                reservation.close(); opening.signal.close(); return rejected("BUSY")
            }
            openings[context] = opening
        }
        try {
            executor.execute {
                var dispatcher: BotNativeWorkspaceTransferDispatcher? = null
                try {
                    beforeDocumentConstructionForTest()
                    val mayConstruct = synchronized(lock) { !stopped && !retired.get() && openings[context] === opening }
                    if (!mayConstruct) {
                        synchronized(lock) { openings.remove(context, opening) }
                        opening.reservation.close(); opening.signal.close()
                        opening.result.completeExceptionally(IllegalStateException("SESSION_ENDED")); opening.done.complete(null)
                        return@execute
                    }
                    dispatcher = BotNativeWorkspaceTransferDispatcher(session, context, privateDirectory, client,
                        onUpstreamUnauthorized = { call -> onUnauthorized(call) }, resolveRequest = { null }, afterChunkIo = afterChunkIo,
                        deleteStagingForTest = deleteStagingForTest, beforeBrokerForTest = beforeBrokerForTest, onStagingFailure = {
                            opening.signal.fire(currentWorker.get()); afterStagingFailureForTest()
                        },
                        idleTimeoutMsForTest = idleTimeoutMsForTest, retryInExclusiveDirectory = retryInExclusiveDirectory)
                    afterDocumentConstructionForTest()
                    val document = Document(context, dispatcher, reservation, opening.signal, retired)
                    opening.signal.document = document
                    val installed = synchronized(lock) {
                        if (stopped || retired.get()) false else { openings.remove(context, opening); documents[context] = document; true }
                    }
                    if (installed) {
                        opening.result.complete(document); opening.done.complete(null)
                    } else {
                        closeLateOpening(opening, dispatcher, IllegalStateException("SESSION_ENDED"))
                    }
                } catch (error: Throwable) {
                    if (dispatcher == null) {
                        synchronized(lock) { openings.remove(context, opening) }
                        reservation.close(); opening.signal.close(); opening.done.complete(null); opening.result.completeExceptionally(error)
                    } else closeLateOpening(opening, dispatcher, error)
                }
            }
        } catch (error: Throwable) {
            synchronized(lock) { openings.remove(context, opening) }
            reservation.close(); opening.signal.close(); opening.result.completeExceptionally(error); opening.done.complete(null)
        }
        return OpeningStages(view(opening.result), view(opening.done))
    }

    /** Keep the opening visible to session retirement until the late dispatcher is closed. */
    private fun closeLateOpening(opening: Opening, dispatcher: BotNativeWorkspaceTransferDispatcher, reason: Throwable) {
        fun finish(error: Throwable?) {
            opening.signal.close()
            synchronized(lock) {
                openings.remove(opening.context, opening)
                if (error != null) cleanupFailures.record(error)
            }
            complete(opening.done, error)
        }
        try {
            opening.reservation.submit { dispatcher.closeAfterOwnedWork(); afterCloseForTest() }.whenComplete { _, error -> finish(error) }
        } catch (error: Throwable) { finish(error) }
        opening.result.completeExceptionally(reason)
    }

    internal inner class Document internal constructor(
        val context: String,
        internal val dispatcher: BotNativeWorkspaceTransferDispatcher,
        internal val closeReservation: BotNativeWorkspaceCleanupExecutor.Reservation,
        private val failureSignal: FailureSignal,
        internal val retired: AtomicBoolean,
    ) {
        internal val entries = LinkedHashMap<String, Operation>() // owner lock
        internal val activeHandles = HashSet<String>() // owner lock
        internal var stopped = false // owner lock
        internal var closing: CompletableFuture<Void>? = null // owner lock
        internal val cleanupFailures = FailureLedger(MAX_DOCUMENT_FAILURES) // owner lock

        internal fun finishSignal() = failureSignal.close()
        internal val signalDone: CompletableFuture<Void> get() = failureSignal.done

        /** A transfer request is admitted only if a cleanup slot was reserved first.
         * A test bridge must complete its 401 acknowledgement outside gate/session locks,
         * including when that ticket becomes stale, and must not wait for this owner.
         */
        fun submit(envelope: JsonObject, onUnauthorizedClaim: (() -> CompletionStage<Boolean>)? = null): Admission {
            val id = string(envelope, "id") ?: return Admission.Rejected("INVALID_REQUEST")
            val op = string(envelope, "op") ?: return Admission.Rejected("INVALID_REQUEST")
            val ctx = string(envelope, "context") ?: return Admission.Rejected("INVALID_REQUEST")
            if (!ID.matches(id) || ctx != context || op !in OPS) return Admission.Rejected("INVALID_REQUEST")
            val args = envelope["args"] as? JsonObject ?: return Admission.Rejected("INVALID_REQUEST")
            // Serialize every in-flight operation on the same handle, including transfer.cancel.
            val handle = if (op in HANDLE_OPS) string(args, "transfer") ?: return Admission.Rejected("INVALID_REQUEST") else null
            if (handle != null && !HANDLE.matches(handle)) return Admission.Rejected("INVALID_REQUEST")
            val reservation = cleanup.reserve() ?: return Admission.Rejected("BUSY")
            val call = dispatcher.call(envelope) // validates bounded metadata only; no I/O
            val operation = Operation(this, id, op, handle, call, reservation, onUnauthorizedClaim)
            synchronized(lock) {
                if (retired.get() || this.stopped || this@BotNativeWorkspaceTransferJointOwner.stopped || dispatcher.hasStagingFailure()) {
                    reservation.close(); return Admission.Rejected("SESSION_ENDED")
                }
                if (entries.size >= MAX_REQUESTS || id in entries || (handle != null && handle in activeHandles)) {
                    reservation.close(); return Admission.Rejected("BUSY")
                }
                entries[id] = operation; if (handle != null) activeHandles.add(handle); calls[call] = operation
            }
            try { executor.execute { runOperation(operation) } }
            catch (error: RejectedExecutionException) { finishWorker(operation, null, error) }
            return Admission.Accepted(operation)
        }

        /** Stop this document promptly; completion includes its active calls and broker close. */
        fun retire(): CompletionStage<Void> {
            val plan = synchronized(lock) { retireDocumentLocked(this) }
            executePlan(plan)
            return view(plan.completion)
        }
    }

    internal sealed class Admission {
        class Accepted(val operation: Operation) : Admission()
        class Rejected(val code: String) : Admission()
    }

    /** A real 401 won, but owned-resource retirement could not be confirmed. */
    internal class UnauthorizedRetirementFailure(cause: Throwable) : IllegalStateException("SESSION_ENDED cleanup failed", cause) {
        val httpStatus: Int = 401
    }

    /** Bounded snapshot; omitted counts additional failure events, not distinct exceptions. */
    internal class RetirementFailures internal constructor(
        val failures: List<Throwable>, val omitted: Long,
    ) : IllegalStateException("Transfer retirement failed (${failures.size} retained, $omitted omitted)")

    internal class FailureLedger(private val limit: Int) {
        private val failures = ArrayList<Throwable>()
        private var omitted = 0L
        fun record(error: Throwable) {
            if (failures.size < limit) failures.add(error)
            else if (omitted < Long.MAX_VALUE) omitted++
        }
        fun snapshot(): RetirementFailures? =
            if (failures.isEmpty() && omitted == 0L) null else RetirementFailures(failures.toList(), omitted)
    }

    private fun recordDocumentFailure(document: Document, error: Throwable) {
        document.cleanupFailures.record(error)
        cleanupFailures.record(error)
    }

    internal inner class Operation internal constructor(
        internal val document: Document, val id: String, internal val op: String, internal val handle: String?,
        internal val call: BotNativeWorkspaceTransferDispatcher.Call,
        internal val reservation: BotNativeWorkspaceCleanupExecutor.Reservation,
        internal val onUnauthorizedClaim: (() -> CompletionStage<Boolean>)?,
    ) {
        internal val resultFuture = CompletableFuture<String>()
        /** The returned stage cannot complete the owner's internal settlement future. */
        val result: CompletionStage<String> get() = view(resultFuture)
        internal val settled = CompletableFuture<Void>()
        internal val workerBoundary = CompletableFuture<Void>()
        internal var started = false // owner lock
        internal var workerExited = false // owner lock
        internal var cancelled = false // owner lock
        internal var cleanupDone = false // owner lock
        internal var cleanupFailure: Throwable? = null // owner lock
        internal var response: String? = null // owner lock
        internal var workerFailure: Throwable? = null // owner lock
        internal var terminal = false // owner lock
        internal val cancelledStage = CompletableFuture<Boolean>()

        /** Prompt: disk/network cancellation runs on the reserved cleanup worker. */
        fun cancel(): CompletionStage<Boolean> {
            val plan = synchronized(lock) {
                if (terminal || cancelled || document.stopped || this@BotNativeWorkspaceTransferJointOwner.stopped || op !in CANCELLABLE) null else markCancelledLocked(this)
            } ?: return CompletableFuture.completedFuture(false)
            executeCancellation(plan)
            return view(cancelledStage)
        }
    }

    private inner class Cancellation(val operation: Operation)
    private inner class DocumentPlan(val document: Document, val cancellations: List<Cancellation>,
        val entries: List<CompletableFuture<Void>>, val completion: CompletableFuture<Void>, val first: Boolean)

    /** A pre-reserved signal never runs broker or user work on the thread reporting failure. */
    internal inner class FailureSignal(val reservation: BotNativeWorkspaceCleanupExecutor.Reservation) {
        private val claimed = AtomicBoolean(false)
        @Volatile var document: Document? = null
        val done = CompletableFuture<Void>()
        fun close() {
            if (claimed.compareAndSet(false, true)) { reservation.close(); done.complete(null) }
        }
        fun fire(origin: Operation?) {
            if (!claimed.compareAndSet(false, true)) return
            fun retire() {
                try {
                    val plan = synchronized(lock) {
                        document?.takeIf { documents[it.context] === it }?.let { retireDocumentLocked(it) }
                    }
                    plan?.let(::executePlan)
                    done.complete(null)
                } catch (error: Throwable) { done.completeExceptionally(error) }
            }
            try {
                reservation.submit {
                    afterFailureSignalForTest()
                    // A failure inside execute may accompany a real 401; let that call notify the
                    // session owner before quarantine can cancel its ticket.
                    if (origin == null || origin.op !in MAY_RECEIVE_401) retire()
                    else origin.workerBoundary.whenComplete { _, _ -> retire() }
                }.whenComplete { _, error -> if (error != null) done.completeExceptionally(error) }
            } catch (error: Throwable) { done.completeExceptionally(error) }
        }
    }

    private fun markCancelledLocked(operation: Operation): Cancellation {
        operation.cancelled = true
        operation.call.signalOwnedCancellation()
        return Cancellation(operation)
    }
    private fun executeCancellation(plan: Cancellation) {
        val operation = plan.operation
        try {
            operation.reservation.submit { operation.call.cancelOwned(); afterCancelForTest() }.whenComplete { _, error ->
                synchronized(lock) { operation.cleanupDone = true; operation.cleanupFailure = error }
                finishIfReady(operation)
            }
        } catch (error: Throwable) {
            synchronized(lock) { operation.cleanupDone = true; operation.cleanupFailure = error }
            finishIfReady(operation)
        }
    }
    private fun runOperation(operation: Operation) {
        var response: String? = null; var failure: Throwable? = null
        try {
            beforeWorkerClaimForTest()
            val allowed = synchronized(lock) {
                if (stopped || operation.document.retired.get() || operation.document.stopped || operation.cancelled || operation.document.dispatcher.hasStagingFailure()) false
                else { operation.started = true; true }
            }
            if (allowed) {
                afterWorkerClaimForTest(operation.id)
                currentWorker.set(operation)
                try { response = operation.call.execute() }
                finally { currentWorker.remove(); operation.workerBoundary.complete(null) }
                afterCallReturnedForTest()
            }
            else failure = IllegalStateException("SESSION_ENDED")
        } catch (error: Throwable) { failure = error }
        finally { operation.workerBoundary.complete(null) }
        finishWorker(operation, response, failure)
    }
    private fun finishWorker(operation: Operation, response: String?, failure: Throwable?) {
        synchronized(lock) {
            operation.workerExited = true; operation.response = response; operation.workerFailure = failure
        }
        finishIfReady(operation)
    }
    private fun finishIfReady(operation: Operation) {
        var error: Throwable? = null; var response: String? = null; var wasCancelled = false; var finish = false
        var waitForRetirement: CompletableFuture<Void>? = null
        synchronized(lock) {
            if (!operation.terminal && operation.workerExited && (!operation.cancelled || operation.cleanupDone)) {
                operation.terminal = true; finish = true; wasCancelled = operation.cancelled
                error = if (wasCancelled) operation.cleanupFailure ?: (operation.workerFailure as? StagingCleanupFailure) else operation.workerFailure
                if (error == null && retirementInitiator !== operation && operation.document.dispatcher.hasStagingFailure())
                    error = StagingCleanupFailure()
                if (error != null && (wasCancelled || operation.document.stopped || error is StagingCleanupFailure))
                    recordDocumentFailure(operation.document, error!!)
                response = operation.response
                if (!wasCancelled && retirementInitiator === operation) waitForRetirement = retirement
                operation.document.entries.remove(operation.id, operation)
                operation.handle?.let { operation.document.activeHandles.remove(it) }
                calls.remove(operation.call)
            }
        }
        if (!finish) return
        if (!wasCancelled) operation.reservation.close()
        if (error == null) {
            // Release the retirement barrier before invoking externally attached result callbacks.
            // Otherwise a result callback which observes retirement could wait on itself.
            operation.settled.complete(null)
            if (wasCancelled) operation.cancelledStage.complete(true)
            if (wasCancelled) operation.resultFuture.complete(cancelledResponse(operation.id, operation.document.context))
            else if (waitForRetirement != null) {
                val actualResponse = response!!
                waitForRetirement!!.whenComplete { _, retirementError ->
                    if (retirementError == null) operation.resultFuture.complete(actualResponse)
                    else operation.resultFuture.completeExceptionally(UnauthorizedRetirementFailure(retirementError))
                }
            } else operation.resultFuture.complete(response!!)
        } else {
            operation.settled.completeExceptionally(error)
            if (wasCancelled) operation.cancelledStage.completeExceptionally(error)
            operation.resultFuture.completeExceptionally(error)
        }
    }

    /** Session retirement is prompt and joins all documents including late constructions. */
    fun retire(): CompletionStage<Void> = view(retireExcept(null))
    private fun retireExcept(initiator: Operation?): CompletionStage<Void> {
        val plans: List<DocumentPlan>; val openingStages: List<CompletableFuture<Void>>; val completion: CompletableFuture<Void>
        synchronized(lock) {
            retirement?.let { return it }
            stopped = true; completion = CompletableFuture(); retirement = completion
            openingStages = openings.values.map { it.done }
            plans = documents.values.toList().map { retireDocumentLocked(it, initiator) }
        }
        executeRetirement(plans, openingStages, completion)
        return completion
    }
    private fun onUnauthorized(call: BotNativeWorkspaceTransferDispatcher.Call) {
        val operation = synchronized(lock) {
            calls[call]?.takeIf { !stopped && !it.cancelled && !it.terminal && it.started &&
                it.document.entries[it.id] === it && !it.document.stopped }
        } ?: return
        // Recheck in retireExcept under the same lock so a late 401 cannot retire a replacement.
        retireIfCurrent(operation)
    }
    private fun retireIfCurrent(operation: Operation) {
        val plans: List<DocumentPlan>; val openingStages: List<CompletableFuture<Void>>; val completion: CompletableFuture<Void>
        synchronized(lock) {
            if (stopped || operation.cancelled || operation.terminal || calls[operation.call] !== operation ||
                operation.document.entries[operation.id] !== operation || operation.document.stopped) return
            stopped = true; completion = CompletableFuture(); retirement = completion; retirementInitiator = operation
            openingStages = openings.values.map { it.done }
            plans = documents.values.toList().map { retireDocumentLocked(it, operation) }
        }
        val bridge = try { operation.onUnauthorizedClaim?.invoke() } catch (error: Throwable) {
            synchronized(lock) { cleanupFailures.record(error) }
            null
        }
        if (bridge == null) executeRetirement(plans, openingStages, completion)
        else bridge.whenComplete { accepted, error ->
            if (error != null) synchronized(lock) { cleanupFailures.record(error) }
            executeRetirement(plans, openingStages, completion, endSession = error != null || accepted == true)
        }
    }
    private fun executeRetirement(plans: List<DocumentPlan>, openingStages: List<CompletableFuture<Void>>, completion: CompletableFuture<Void>, endSession: Boolean = true) {
        val sessionStage = CompletableFuture<Void>()
        fun sessionFinished(error: Throwable?) {
            if (error != null) synchronized(lock) { cleanupFailures.record(error) }
            complete(sessionStage, error)
        }
        try {
            sessionReservation.submit { try { if (endSession) session.markEnded() } finally { executor.shutdown() } }
                .whenComplete { _, error -> sessionFinished(error) }
        } catch (error: Throwable) { executor.shutdown(); sessionFinished(error) }
        plans.forEach(::executePlan)
        CompletableFuture.allOf(*(openingStages + plans.map { it.completion } + sessionStage).toTypedArray())
            .whenComplete { _, error ->
                val failures = synchronized(lock) { cleanupFailures.snapshot() }
                complete(completion, failures ?: error)
            }
    }
    private fun retireDocumentLocked(document: Document, initiator: Operation? = null): DocumentPlan {
        document.closing?.let { return DocumentPlan(document, emptyList(), emptyList(), it, false) }
        document.stopped = true
        val completion = CompletableFuture<Void>(); document.closing = completion
        val entries = document.entries.values.toList()
        val cancellations = entries.filter { !it.cancelled && !it.terminal && it !== initiator }.map(::markCancelledLocked)
        return DocumentPlan(document, cancellations, entries.map { it.settled }, completion, true)
    }
    private fun executePlan(plan: DocumentPlan) {
        if (!plan.first) return
        plan.cancellations.forEach(::executeCancellation)
        CompletableFuture.allOf(*plan.entries.toTypedArray()).whenComplete { _, operationError ->
            fun finish(closeError: Throwable?, signalError: Throwable?) {
                val failure: Throwable?
                synchronized(lock) {
                    if (closeError != null) recordDocumentFailure(plan.document, closeError)
                    if (signalError != null) recordDocumentFailure(plan.document, signalError)
                    failure = plan.document.cleanupFailures.snapshot() ?: operationError
                    documents.remove(plan.document.context, plan.document)
                }
                complete(plan.completion, failure)
            }
            fun afterClose(closeError: Throwable?) {
                plan.document.finishSignal()
                plan.document.signalDone.whenComplete { _, signalError -> finish(closeError, signalError) }
            }
            try {
                plan.document.closeReservation.submit { plan.document.dispatcher.closeAfterOwnedWork(); afterCloseForTest() }.whenComplete { _, closeError ->
                    afterClose(closeError)
                }
            } catch (error: Throwable) { afterClose(error) }
        }
    }
    private fun <T> failed(error: Throwable): CompletableFuture<T> = CompletableFuture<T>().also { it.completeExceptionally(error) }
    private fun <T> view(stage: CompletionStage<T>): CompletionStage<T> = stage.thenApply { it }
    private fun complete(future: CompletableFuture<Void>, error: Throwable?) {
        if (error == null) future.complete(null) else future.completeExceptionally(error)
    }
    private fun string(obj: JsonObject, name: String) = (obj[name] as? JsonPrimitive)?.takeIf { it.isString }?.content
    private fun cancelledResponse(id: String, context: String) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", false)
        put("error", buildJsonObject { put("code", "CANCELLED"); put("retryable", false) })
    }.toString()
    companion object {
        private const val MAX_DOCUMENTS = 8
        private const val MAX_REQUESTS = 8
        private const val MAX_DOCUMENT_FAILURES = 8
        private const val MAX_SESSION_FAILURES = 16
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private val HANDLE = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        private val OPS = setOf("upload.open", "upload.write", "upload.finish", "download.open", "download.read", "transfer.cancel")
        private val HANDLE_OPS = setOf("upload.write", "upload.finish", "download.read", "transfer.cancel")
        private val CANCELLABLE = OPS - "transfer.cancel"
        private val MAY_RECEIVE_401 = setOf("upload.finish", "download.open")
    }
}
