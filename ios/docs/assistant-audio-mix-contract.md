# Assistant audio mixing: authorization and delivery contract

Status: no assistant mixing tool is offered. Audited against `26e78672`; the single-use authorization and source hosts have independently testable primitives. They are not wired to ChatSession or a model; the feature remains blocked on host integration described below.

## Existing boundaries

- `ChatSession.fileHostTool` offers `file_create`; `conversationFiles()` supplies only ready files created in that conversation and files created in the current request, indexed by name. The ZIP input is resolved against that map, not a model-supplied filesystem path. The existing WAV writer makes a synthesized beat; it does not read a recording or render speech. See [ChatSession](../Sources/App/ChatSession.swift), [ChatFileCreation](../Sources/App/ChatFileCreation.swift), and [DocumentCreation](../Sources/AssistantDocuments/DocumentCreation.swift).
- The chat document picker stages a selected file and balances security-scoped access when obtained. The attachment store then requires `ChatAttachmentReader` to read it as supported content; the reader has no audio branch and falls back to text, so ordinary binary audio is not a supported chat attachment. A picker selection alone is not a request-scoped grant to an assistant tool. See [ChatAttachmentPickers](../Sources/App/ChatAttachmentPickers.swift), [ChatAttachmentModels](../Sources/App/ChatAttachmentModels.swift), and [ChatAttachmentReader](../Sources/App/ChatAttachmentReader.swift).
- Speech-input recording authorization is a single recording gesture tied to a provider and consumed for transcription. It is not a grant to retain that recording or use it for mixing. Model-provider sharing consent has a different purpose. See [ConfiguredProviderSpeech](../Sources/App/ConfiguredProviderSpeech.swift) and [ChatSession](../Sources/App/ChatSession.swift).
- The settings speech screen owns its TTS and mixed CAF URLs privately, retires them on replacement or close, and leases a shared result while the share sheet is active. Its Files picker permits a direct user-initiated mix, not assistant access. Those temporary results are not in `conversationFiles()`. See [AudioSpeechCreationView](../Sources/App/AudioSpeechCreationView.swift) and [AudioSpeechTemporaryFiles](../Sources/AssistantDocuments/AudioSpeechTemporaryFiles.swift).
- Created-file cards already return a local result to the person for preview, save, share or removal; delivery is initiated by the person. The store enforces eight files per request and 100 MiB of pending files, with delayed deletion after a completed share. Its current write interface accepts `Data`, and the card labels an unrecognized format as ZIP, so CAF needs an explicit integration and label. See [ChatCreatedFiles](../Sources/App/ChatCreatedFiles.swift) and [ChatCreatedFileViews](../Sources/App/ChatCreatedFileViews.swift).

## Minimal proposed contract

1. The person explicitly selects a recording or an existing generated speech result for **local mixing in this conversation**. A Files selection must use the picker-provided authorization; an existing speech result must be actively selected while still available. Clearly identify the source and the local operation. Do not treat text in a model response, an old recording gesture, provider-sharing consent, a filename, or a path as this grant.
2. The host records a single-use grant bound to the current conversation, user request, source identity and source revision, and the local mix operation. It retains or leases the selected app-owned source until the worker stops; a removed, replaced, missing, revoked or expired source fails closed. The model receives only an opaque request-scoped source handle. The host resolves the handle against the grant and its own source registry, never a model-supplied URL, relative path or guessed filename. Handles from another request or conversation must fail. Do not put local paths or audio data in the tool result or logs.
3. A candidate command is `audio_mix(source_handle, bpm)` where `bpm` is optional and restricted to 60–180 (default 100). One grant authorizes one invocation only; repeated calls require a new explicit grant. The host supplies the destination, checks request and grant state before work and before publishing, and propagates cancellation to the worker and any pending file coordination. Cancellation, source removal, revocation, an obsolete request or processing failure must not publish a successful result. Release the source lease only after the worker stops and remove the partial output.
4. Use the existing offline mixer limits: at most 120 seconds, 32 MiB input, mono or stereo at 8–192 kHz, and 4,096-frame buffers. The result is a mono 32 kHz CAF with a synthesized pulse that ducks under loud input; it is not music generation, singing, or voice isolation. Reject unsupported, silent, oversized, unavailable or not-yet-downloaded sources with a bounded, localized user-facing explanation. The picker/provider source must remain authorized and coordinated while read, or be copied into protected app-owned storage under that authorization before the grant is issued; don't assume a raw external path remains accessible.
5. Stage a protected output in app-owned storage, enforce available-space and created-file quotas, and atomically adopt it into the created-file store only after processing and the final request/grant checks succeed. Add CAF type labeling and a usable preview or playback path. Attach the card to the correct reply and report only its opaque result identity and safe display metadata to the model. Save/share remain explicit user actions; cancellation of those sheets keeps the card. Protect an in-progress share from premature retirement and honor delayed cleanup. Never automatically upload audio or use a sharing consent as permission to do so.

## Work still required before offering the tool

- Integrate a dedicated audio picker and explicit request-bound approval UI without weakening the existing text/image attachment checks. Connect ChatSession request, cancellation, switch and source-replacement events to the new source host. Its methods are trusted-host interfaces, not proof that a person approved; no UI or bridge currently calls them. The speech screen must lease its source through the copy.
- Connect the bounded worker to request cancellation and stale-result checks; add bounded, protected, atomic file adoption to the created-file store and CAF presentation. The current detached `file_create` task and its `Data`-based store interface are not a complete cancellation or streaming handoff for this operation.
- Add integration tests for real picker access and denial, source replacement/revocation, provider coordination and cancellation, worker output cleanup, quota/disk failures, stale completions, and result/share lifetimes. Validate real picker, playback and share behavior separately on supported iOS versions before release.

## Implemented authorization handoff primitive

`AudioMixAuthorization.commit` checks a claimed, unexpired, unrevoked lease,
context and caller-supplied source version, checks whether its calling task is
already cancelled, consumes the grant, and invokes a short synchronous host
handoff without suspending the authorization actor. A successful or throwing
handoff cannot be retried with the same lease. A revoke already handled by this
actor prevents the handoff. A revoke enqueued after a handoff begins cannot
retroactively undo it. Tests cover matching and cross-request/version cases,
expiry, revocation, cancellation already observed at the check, failing
handoffs, and simultaneous attempts.

This primitive is **not** a completed request/attachment/output transaction.
The caller must keep the source lease alive until processing has stopped and
serialize source removal, request cancellation and conversation switches with
revocation before handoff. In particular, a caller-supplied version can become
stale if the host allows concurrent source changes, and cancellation alone may
race after `Task.checkCancellation()`. A synchronous closure must publish only
when those host invariants hold and must undo its own partial changes on error;
it cannot wait for async work or move an unbounded file. The actor cannot
validate an external store, stop the mixer, coordinate a file provider, protect
a staged output, enforce quotas, or roll back closure side effects. Do not use
this method as permission to expose files, audio bytes, paths, or handles to a
model. No existing tool, picker, playback, or created-file card selects it.

The authorization tests can be typechecked without an iOS build; the small
`Tests/AudioMixAuthorizationStandalone/AudioMixCommitChecks.swift` executable
also exercises the actor with no audio files or devices. This is not an iOS
app, mixer, provider, picker, sharing or end-to-end validation.

From the repository root, a lightweight local check is:

```sh
scratch="$(mktemp -d "${TMPDIR:-/tmp}/audio-mix-check.XXXXXX")"
swiftc -swift-version 5 -parse-as-library \
  ios/Sources/AssistantDocuments/AudioMixAuthorization.swift \
  ios/Tests/AudioMixAuthorizationStandalone/AudioMixCommitChecks.swift \
  -o "$scratch/AudioMixCommitChecks"
"$scratch/AudioMixCommitChecks"
```


## Selected-source host candidate

`AudioMixSelectedSource` is an unwired trusted-host actor. The host calls
`begin` with the actual current conversation and request, `select` only after
an intentional source selection, and `approve` only after a separate explicit
user approval for this request. Selection alone is never approval. The actor
returns only a selection's size/duration and, after approval, a random one-use
handle. `use` invokes a trusted local consumer with a private staged URL; it
must not expose that URL or the audio to a model or publish output. These APIs
cannot themselves prove a real user gesture or that the caller's context is
current. The future ChatSession integration must enforce both and call
`begin`, `revoke`, or `cancel` on every relevant request, selection, source and
conversation change. No such calls are present today.

The picker path requires security-scoped access and file coordination. The
app-owned path is disabled unless the caller supplies a dedicated trusted
source directory, and rejects paths outside it. Callers must lease a temporary
speech source until its copy finishes. Import checks regular files, symlinks,
cloud placeholders, identity and mutation during copy; it uses a bounded copy
(up to 32 MiB), available-space reserve, app-private staging directory/file
permissions and iOS file protection, and validates audio duration (up to 120
seconds), channels and sample rate. Matching device/inode across coordination
is intentionally conservative and may reject some file providers; actual iOS
provider behavior has not been verified. The staged copy is a new snapshot: it
does not watch the original. The host must revoke it if a selected source is
replaced, removed or its approval is withdrawn. Silence is rejected later by
the mixer, not by this metadata check.

Replacement, expiry, revocation, cancellation and request switch invalidate the
handle. An in-flight consumer receives cancellation; its input remains until it
stops, even if it ignores cancellation, and a stale result is discarded.
`cleanupStatus` reports outstanding imports/workers and failed removals without
paths; `retryCleanup` retries only this host's failed removals. A provider that
blocks coordination or a consumer that ignores cancellation can delay cleanup.
Temporary files also need an owned, safe crash-recovery cleanup policy before
shipping: a terminated process cannot report or retry removal. File protection
and the local container are not a promise of immediate deletion after a crash.

The independent check passes a selected, approved copy into the real offline
`AudioSpeechMixer`; the output remains in the test's private temporary folder.
It is not connected to created-file cards, atomic output adoption or a model.
A caller must independently clean up outputs on cancellation/failure and use a
request-bound, atomic output handoff before reporting success. Do not conflate
this source host with `AudioMixAuthorization.commit`: the host owns its own
source-use state to avoid a cross-actor authorization race; neither component
alone provides the complete publication transaction.

A local source-and-mixer check (no simulator or external dependencies) can be
run from the repository root:

```sh
scratch="$(mktemp -d "${TMPDIR:-/tmp}/audio-source-check.XXXXXX")"
swiftc -swift-version 5 -parse-as-library \
  ios/Sources/AssistantDocuments/AudioMixAuthorization.swift \
  ios/Sources/AssistantDocuments/AudioSpeechMixer.swift \
  ios/Sources/AssistantDocuments/AudioMixSelectedSource.swift \
  ios/Tests/AudioMixAuthorizationStandalone/AudioMixSourceChecks.swift \
  -o "$scratch/AudioMixSourceChecks"
"$scratch/AudioMixSourceChecks"
```
