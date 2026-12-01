package com.wangzan101.mika.woowbot

import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage

/**
 * Unwired dispatcher boundary. Construction must be side-effect-free: no I/O, resource
 * acquisition, scheduling or completion. Both methods must return promptly and not wait
 * for network, disk, another thread or the WebView. start must not synchronously call back
 * into the gate or lifecycle. It only initiates asynchronous work; cancel targets only
 * this operation and is safe before or after start. Scheduling a later unchecked start
 * inside start does not extend the gate's start-versus-retirement guarantee to that work.
 */
internal interface BotNativeWorkspacePreparedOperation {
    /** Signal only an actual upstream HTTP 401, never a page claim or another session-ended condition. */
    fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit)
    /** Release any completion held during start; call outside the gate even if start throws. */
    fun afterStart() {}
    fun cancel()
    /** Completes only after cancellation cleanup. Blocking implementations must override this. */
    fun cancelAsync(): CompletionStage<Void> {
        cancel()
        return CompletableFuture.completedFuture(null)
    }
}

/** A validation result to deliver after the gate start boundary, never as a start callback. */
internal class BotNativeWorkspacePreparedRejection(val response: String) : BotNativeWorkspacePreparedOperation {
    override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
        error("A prepared rejection must be delivered outside the start boundary")
    }
    override fun cancel() {}
}

/** Candidate-only hooks; bind is side-effect-free and accepted is prompt under the gate boundary. */
internal interface BotNativeWorkspaceTicketAware {
    fun bindTicket(ticket: BotNativeWorkspaceGate.Ticket)
}
internal interface BotNativeWorkspaceDeliveryAware {
    fun deliveryAccepted()
}

/** A 401 initiator with asynchronous cleanup that must join session retirement. */
internal interface BotNativeWorkspaceUnauthorizedCleanup
