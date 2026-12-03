# Website sharing core and host integration

This supersedes the unregistered text candidate in `9e88cd32`. That experiment and its synthetic-verifier tests are retained as historical code, not the integration entry point. The new `BotWebShareBridge` is implemented here; **BotServiceActivity integration belongs to the product owner and is not part of this worktree/commit**. Product compatibility reference: `92e4c080`. No APK/device execution is claimed by an isolated SDK compile.

## Fixed host API

```kotlin
// UI thread, AFTER WebViewCompat.setProfile (the first call on a new WebView), BEFORE load/restore.
val share: BotWebShareBridge? = BotWebShareBridge.install(
    activity: Activity, view: WebView, serviceId: String, profileName: String,
    origin: String, isSelected: () -> Boolean,
    canOpenChooser: () -> Boolean = { true }, // host save/reload precondition; use named callbacks
)
share?.beforeNavigation()  // before native main-frame navigation; onPageStarted also invalidates
share?.historyNavigation() // immediately BEFORE goBack/goForward AND in doUpdateVisitedHistory
share?.bind(url)           // url: String?, ONLY onPageCommitVisible
share?.pause()             // host pause, parking, or loss of interaction eligibility
share?.resume()            // resumed/visible eligible view: re-handshake an already committed document
share?.close()             // before destroy/removal; permanent listener/script removal
share?.hasHandoff          // main-thread Boolean: chooser owns a request, including host pause
```

Constructor is private. One instance per WebView. HTTPS and both DOCUMENT_START_SCRIPT / WEB_MESSAGE_LISTENER are mandatory; install returns null otherwise. Do not call bind onPageFinished or merely because loadUrl returned. `isSelected` must verify this exact view/service/profile, enabled service, resumed/attached/shown/revealed host and no competing product overlays. Do not require WebView window focus while its native confirmation is visible. If commit occurs before the host is revealed, call resume again when it becomes eligible. resume can rebind even if the first handshake was dropped while ineligible. No ActivityResult launcher is required: a private intermediary Activity owns chooser result and its IntentSender.

## Authorization and routing

The WebView callback's actual origin and main-frame flag, immutable installed view/service/profile and the host's current selection predicate gate every accepted request. Exact selected HTTPS origin rules are used, never wildcards. Document-start JS is main-frame only. bind evaluates a new native challenge in the current top-level page; its returned reply proxy and epoch route future requests/replies. Navigation/pause/close invalidate the native generation and old callbacks. A positive native confirmation rechecks current selection/generation and expiry before publication and launch. It displays the authenticated source plus title/text/URL and safe filenames, MIME types and sizes. Obscured/partially obscured touch events are rejected on the positive button.

**The challenge/epoch is routing and cancellation state, not independent document attestation or authorization.** Renderer activation is an additional advisory check; a renderer can forge it. Same-origin page code (including XSS) can request a native prompt, but cannot bypass the required native confirmation. There is no claimed OS document token. AndroidX 1.12.1's cached JavaScriptReplyProxyImpl uses getOrCreatePeer; proxy identity comparison relies on that WebView implementation behavior and must be validated by the real WebView multi-chunk test. Changed wrappers fail closed. A compromised renderer/native process is outside this trust model. The host must call historyNavigation immediately before native goBack/goForward and from doUpdateVisitedHistory, including pushState/replaceState traversal. It retires pending approval/handoff and re-handshakes the current document while preserving an existing commitment; it cannot create one before onPageCommitVisible. Repeated notifications invalidate again safely. beforeNavigation alone is not suitable for SPA history because no subsequent document commit may occur. Already chooser-owned file leases retain their independent deadline.

Official API context: [WebMessage bridge and reply lifetime](https://developer.android.com/develop/ui/views/layout/webapps/native-api-access-jsbridge), [JavaScriptReplyProxy](https://developer.android.com/reference/androidx/webkit/JavaScriptReplyProxy). Neither promises an OS document identity token.

## Web-facing behavior

The script installs navigator.share/canShare only when BOTH are absent; existing native implementations are preserved. It supports title/text/HTTPS URL (relative URLs resolved against document.baseURI), and File arrays with the following conservative metadata limits. Unknown data members are ignored by JS; unknown native wire fields are rejected. It does not claim arbitrary format support or complete Web Share specification equivalence.

- At most 4 files; each 1 byte through 2 MiB; combined at most 4 MiB.
- PNG (.png), JPEG (.jpg/.jpeg), PDF (.pdf), UTF-8 plain text (.txt), UTF-8 CSV (.csv).
- Preserve safe basename, at most 128 UTF-8 bytes; no paths, leading dot, surrounding whitespace, controls, directional formatting characters or mismatched extension.
- Title 1024, text 8192, URL 2048 UTF-8 bytes. HTTPS URL only, no credentials.
- Base64 chunks represent at most 32 KiB, strict per-file offset, sequence ACK, one operation in flight. Native wire size is capped at 48 Ki characters after WebView materializes the string.
- canShare is synchronous metadata/readiness validation. Unsupported metadata returns false; it cannot read file bytes, know current native storage quota or enumerate future Android targets. share can subsequently reject content/quota/OS failures. PNG/JPEG/PDF signatures are consistency checks, not full decoders or malware scanning; CSV/txt are strict UTF-8 without NUL.

Only one pending request per view. A cross-pending work gate remains held through cancellation, worker completion and late lease cleanup, so begin/cancel storms cannot grow the worker queue. The process-wide store also limits reservations to 8 MiB / 8 sessions. A 60-second deadline bounds upload plus confirmation. Denial, timeout, pagehide, ordinary pause, navigation, malformed chunks or worker failure settle/reject and release unpublished storage. Client cancellation never authorizes a chooser.

After confirmation, a private intermediary opens the actual Android chooser with a one-shot explicit PendingIntent. **Opening the chooser does not resolve share.** On API35+, an actual OS EXTRA_CHOOSER_RESULT callback with SELECTED_COMPONENT, COPY, EDIT or UNKNOWN resolves it. UNKNOWN covers redacted cross-profile selection (and OS-defined unknown completed actions). Older callbacks use nonempty EXTRA_CHOSEN_COMPONENT as fallback. Missing or malformed callbacks never imply success. Resolution means Android reported a chooser action, not delivery/receiver completion. Returning without selection rejects AbortError. Because Android activity result codes alone are ambiguous, cancellation waits one second for the queued selection broadcast; a missing/delayed callback fails closed. Launch failure rejects NotAllowedError. Native chooser timeout is two minutes. Host pause while choosing suspends readiness but keeps that result/lease; actual navigation/close aborts the old page's promise. The receiver may finish or cancel its own UI after selection: that is not observable as Web Share delivery status.

## URI lifetime and cleanup

A dedicated non-exported provider supplies unpredictable content://<applicationId>.webshare/<lease>/<index> URIs. SEND/SEND_MULTIPLE use ClipData plus READ grants only; no write/persistable/prefix grants. Provider rejects all mutation APIs and any open mode other than r. Proxy descriptors check lease validity for size and every read callback, including descriptors opened before expiry. A 16-reader permit pool retires permits on lease retirement, with idempotent onRelease, so expired unclosed FDs cannot exhaust future reader quota.

Published files live independently from WebView lifecycle for two minutes from publication. Chooser cancellation/launch failure removes the lease; successful target selection retains it to deadline. Periodic process worker sweep runs once per second, revokes grants and removes files. All provider operations enforce the exact monotonic deadline even before sweep runs. Process startup schedules deletion of ALL old cache entries; no lease is restored after process death. If killed, physical cache bytes can remain until next startup/OS eviction, but no restarted process accepts old URIs. Logical retirement occurs before any fallible grant revocation or deletion. Cleanup errors retain storage accounting for sweep retry, but retired entries can never be read, reopened or republished. Already copied bytes or kernel/recipient cached data cannot be recalled; expiry is not remote erasure.

## Local evidence and CI boundary

`tools/web-share-candidate/run-jvm.py`: 38 tests passed (9 original staging + 11 text-controller/wire + 18 new core tests). `--staging-only`: original 9-test selector retained. `compile-android-adapter.py`: Android SDK 36 + cached WebKit 1.12.1 focused Kotlin compile, resource/host stubs; not Gradle resource merge, APK build, renderer execution or device validation. No local emulator/phone/full rebuild. The actual injected JS adapter passes 10 Node transport-double tests (`node --test tools/web-share-candidate/test-js.cjs`), including chooser result delivery after resume/rebinding. The product owner owns unified API35/36 build/dispatch and host integration. These local tests do not substitute for WebView/OS execution.

ChooserResult review reference: [Android 16 ShareResultSender](https://android.googlesource.com/platform/packages/modules/IntentResolver/+/android-16.0.0_r1/java/src/com/android/intentresolver/ui/ShareResultSender.kt), [ChooserResult API35 constants](https://developer.android.com/reference/android/service/chooser/ChooserResult). Local delete-failure injection verifies read/metadata/publication refusal, permit retirement, retained accounting and successful later sweep.


## Device regression selectors (written and SDK-compiled, NOT executed locally)

Class selectors for the owner's single unified API35/36 CI dispatch:

```
com.wangzan101.mika.woowbot.BotWebShareHostDeviceTest
com.wangzan101.mika.woowbot.BotWebShareProviderDeviceTest
```

Method selectors (append with `#` to the corresponding class):

| Class | Method | Assertions |
|---|---|---|
| BotWebShareHostDeviceTest | nativeAndSystemCancellationSettleAndBackgroundResumeCanShareAgain | Real page tap, native denial, actual chooser Back -> AbortError, Home/resume then text+HTTPS URL selected receiver and resolved result |
| BotWebShareHostDeviceTest | multiChunkCsvAndPngReachCrossUidReceiverWithReadOnlyBytesAfterChooserPause | Real WebView >64KiB CSV across at least 3 sequential ACKs, PNG, native confirmation, chooser selection, separate test APK UID reads exact bytes and safe names/types, rw denied, lease survives chooser pause |
| BotWebShareHostDeviceTest | iframeOpaqueOriginOversizeBadContentAndNavigationNeverLaunch | Same-origin iframe raw request rejected; opaque-origin frame has no bridge; >2MiB canShare=false/TypeError; invalid UTF-8 DataError; actual navigation cancels consent and clears unpublished quota; new page can request again |
| BotWebShareHostDeviceTest | nativeChooserCopyActionResolvesOnApi35And36 | Actual system Copy action resolves through ChooserResult, without a fabricated component callback |
| BotWebShareHostDeviceTest | sameDocumentBackRetiresApprovedPublishAndAllowsFreshShare | Real replaceState A/pushState B; CSV native consent; bounded worker latch holds publication; actual native Back to A rejects AbortError with no chooser; late cleanup clears quota; fresh share reaches cross-UID receiver |
| BotWebShareHostDeviceTest | priorMediaGrantRejectsBeforeAllocationAndKeepsDraftNativePrecondition | Actual host media grantedViews precondition; blocked worker proves begin rejects NotAllowedError before allocation; warning retains original DOM/draft; can retry after clearing fixture state |
| BotWebShareHostDeviceTest | mediaGrantDuringConsentAndPublishQueueRejectsNativePrecondition | Grant appears during consent, then separately while publish is queued; both reject NotAllowedError, clean quota and never hand off; subsequent CSV receiver reads exact bytes |
| BotWebShareHostDeviceTest | chooserHandoffRejectsSyntheticMediaRequestBeforeHostPause | Actual chooser; synthetic same-origin AUDIO_CAPTURE callback while hasHandoff=true and host still RESUMED must deny synchronously once, never grant or create pending/prompt |
| BotWebShareHostDeviceTest | pendingSyntheticMediaConsentWhilePublishQueuedRejectsHandoff | Actual host media consent becomes pending while publication is blocked; final guard rejects handoff, preserves draft and clears quota; renderer cancellation removes the pending prompt without granting |
| BotWebShareProviderDeviceTest | expiredOpenDescriptorsRejectReadsAndReleaseQuotaBeforeReceiverCloses | Real ~121.5-second lease, 16 unclosed unread proxy FDs, write modes denied, expired FD/new open rejected, disk/quota cleanup, fresh lease opens and reads while retired FDs remain, late closes do not consume new permits |

The host class asserts exact target package `io.woowtech.agent.pocomediaqa`, test package `<target>.test`, and distinct installed UIDs. It starts the real BotServiceActivity with debugWebFixture and waits for the product bridge's bound/readiness state. It does not install an alternative adapter, fake a verifier, replace WebViewClient, intercept the chooser, or launch the receiver explicitly. A message event listener observes bound without replacing or reading the product onmessage callback. `BotWebShareReceiverActivity.java` is in androidTest only, runs in the separate test APK process and reports actual UID/bytes/URI/MIME/name/write-denial via a package-targeted test broadcast. The instrumentation does not grant URI access itself.

The provider class stages its lease directly and uses target UID provider access: it is real FD/expiry behavior, **not cross-UID grant evidence**. Its 120-second wait is intentional; class runner budget 900 seconds is sufficient. All ten device cases require the owner's product host integration, APK build and emulator CI run. Local compilation uses stub host/resources and cannot prove merged manifests, UI timing, WebView reply-proxy identity, accessibility chooser labels, callback ordering or OS URI grants. SDK compilation also includes the Java test receiver; XML parse/source placement checks passed. No phone, local emulator, full rebuild, push or dispatch was performed here.

Text-only chooser results now release their empty staging directory immediately; file results retain their lease. JS preserves an outstanding chooser result across a resume handshake that arrives ahead of its old-proxy result, and settles that old request only by its matching reply/timeout; this is covered by the ninth Node test.

The SPA history regression is newly written and requires the owner to wire `historyNavigation()` before native Back and in `doUpdateVisitedHistory`; it was not in run 46999421092. The fixture preserves/restores UiAutomation service info, explicitly enables native view IDs, and sends touchscreen-source MotionEvents. Android 15/16 UiAutomationConnection already defaults to FLAG_REPORT_VIEW_IDS; MotionEvent short obtain defaults to SOURCE_CLASS_POINTER. These explicit settings make the dependency reproducible, without changing native-ID assertions or substituting JavaScript clicks.

## Integrated CI evidence: run 46999421092

[GitHub run](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46999421092) tested product head `1175f17e24e098fba76d629f48d82357c569d519`. Product and androidTest APK builds passed, JavaScript 9/9, Candidate unit 9/9 and Core unit 18/18 passed. Each API had **4/5 share device methods passed, 1 failed**:

| Method | API35 | API36 |
|---|---|---|
| nativeChooserCopyActionResolvesOnApi35And36 | passed | passed |
| nativeAndSystemCancellationSettleAndBackgroundResumeCanShareAgain | passed | passed |
| multiChunkCsvAndPngReachCrossUidReceiverWithReadOnlyBytesAfterChooserPause | passed | passed |
| expiredOpenDescriptorsRejectReadsAndReleaseQuotaBeforeReceiverCloses | passed (121.512s class) | passed (121.527s class) |
| iframeOpaqueOriginOversizeBadContentAndNavigationNeverLaunch | failed at original line 219 | failed at original line 219 |

API35 used WebView 124.0.6367.219; API36 used WebView 133.0.6943.137. The cross-UID receiver case asserts actual CSV/PNG bytes and read-only access, beyond chooser selection alone. Provider expiry is a separate target-UID FD test. Native button ID selection and original pointer-source input worked for the passed cases; missing flags/source are not the observed failure.

The failed assertion checked native dialog absence immediately after loadUrl and ready(). The latter could still be satisfied by the old document before navigation starts. The fix now waits for destination pathname /next plus a new nonempty native binding epoch, then readiness, native dialog disappearance, zero pending quota and no chooser entries. Assertions are retained; native accessibility dismissal may complete asynchronously. This fix and the new SPA-history race case are SDK36-compiled, **not yet executed by CI**; do not count them as passed or presume there is no additional host defect. The SPA case waits for the observed /route-b binding and native Back to /route-a.

Raw logs, original receipts, per-method JSON and hashes are preserved outside tracked source under `build/web-share-ci-evidence/46999421092/`. Focus-suite failures in the same combined run belong to the other owner and are not analyzed here.

## Integrated CI evidence: run 47001925187

[GitHub run](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47001925187) tested `6289ad0455af93faf4aa20feb46517f9151b61e5`, including host historyNavigation calls. The APK build passed; JS 9/9, Candidate unit 9/9 and Core unit 18/18 passed. Original instrumentation status codes were checked against receipts and the exact six-method manifest; none were omitted or skipped.

| Method | API35 | API36 |
|---|---|---|
| nativeChooserCopyActionResolvesOnApi35And36 | passed | passed |
| nativeAndSystemCancellationSettleAndBackgroundResumeCanShareAgain | passed | passed |
| multiChunkCsvAndPngReachCrossUidReceiverWithReadOnlyBytesAfterChooserPause | passed | passed |
| iframeOpaqueOriginOversizeBadContentAndNavigationNeverLaunch | passed | passed |
| expiredOpenDescriptorsRejectReadsAndReleaseQuotaBeforeReceiverCloses | passed | passed |
| sameDocumentBackRetiresApprovedPublishAndAllowsFreshShare | passed | failed: timed out waiting for native Back B to A, original line 286 |

Thus API35 is **6/6**, API36 **5/6**, not a complete sharing pass. The earlier destination-document navigation wait fix is now OS-tested on both APIs. API35 also executed the full SPA race assertions including AbortError, zero chooser handoffs, late quota cleanup and a fresh cross-UID text share. API36 stopped before those assertions; its log does not contain activity focus/history snapshots and cannot establish the exact Back failure cause.

The follow-up changes only HostDeviceTest: create A/B history in a trusted touchscreen click, assert the actual native history entries/canGoBack, then wait for the resumed host and WebView windows to regain focus after native consent. Require a nonempty app accessibility root, no consent button and no IME before one OS GLOBAL_ACTION_BACK. Empty accessibility metadata during dialog teardown is no longer accepted as readiness. Retain real Back traversal, AbortError, no chooser, bounded worker/finally release, zero quota and fresh-share assertions. No JavaScript history.back, direct WebView.goBack, repeated Back, manual bridge calls or product policy bypass is used.

Record history URLs/index/canGoBack, Activity state/finishing/destroyed, host/WebView focus, attachment/visibility, IME and accessibility-root state via diagnostic instrumentation status 2 before/after Back and on timeout. It has no class/test result fields; injecting this diagnostic into both saved CI logs preserved all method outcomes in the CI parser, including the API36 failure. Native history from this fixture contains synthetic reserved URLs only.

[Chromium's history intervention](https://chromium.googlesource.com/chromium/src/+/main/docs/history_manipulation_intervention.md) can skip entries inserted without user activation and also clears skip state when the document receives a gesture. Therefore script-only history setup is an avoidable fixture ambiguity, not a proven explanation of this failure (the old test already tapped Share later). The missing host-window focus barrier is another observable synchronization gap. The new checks make both preconditions explicit without changing the host's Back policy; the follow-up has only passed SDK36 focused compilation and needs the owner's next CI run. No new product/host patch is inferred from the API36 timeout.

Evidence is preserved under `build/web-share-ci-evidence/47001925187/`: original raw logs/receipts, method-results.json, environment fingerprints/WebView versions, CI selector manifest, parser diagnostic check, focused compile log and SHA-256 hashes. Focus-suite results remain outside this ownership.

## Bounded host chooser precondition and permission handoff ownership

`BotWebShareBridge.install(activity, view, serviceId, profileName, origin, isSelected, canOpenChooser = { true })` adds the optional named `canOpenChooser: () -> Boolean` callback. Constructor remains private. The product host must supply its media/location pending/granted precondition; the compatibility default does not detect those host-specific states. `isSelected` stays a passive identity/lifecycle predicate. `canOpenChooser` is invoked only after the real source/main-frame/binding/current checks, at most three times per admitted request: before begin allocates storage, before approve publishes, and after the worker publishes immediately before transferring ownership to the chooser. False or exception returns NotAllowedError and cleans unpublished or not-yet-delivered published data. It may show the host's save/reload warning, but must not navigate, grant permission or mutate the document itself. A true return is followed by a second current check to reject synchronous lifecycle invalidation. Rejected malformed/stale/iframe messages do not trigger this warning callback. Passive navigator.canShare/readiness checks do not call it.

The public main-thread `val hasHandoff: Boolean get() = handoff != null` exposes only chooser ownership, set before launching the intermediary and cleared when its result returns. Retiring a page promise does not prematurely clear chooser ownership or the already delivered lease. The host uses this property to reject new permission requests/grants while chooser work exists, and its canOpenChooser callback rejects already granted or pending permission state. The bridge adds no separate media/location policy and does not weaken destruction of granted WebViews on backgrounding. Direct location and Play feature differences remain host-owned. Host warning resources are `bot_web_share_after_permission_title`/message plus the existing keep-draft/reload actions; those resources and BotServiceActivity are not changed in this worktree.

Four new device methods above bring selectors to **9 Host methods + 1 Provider method = 10**. The first two mutate only the actual host media controller's grantedViews via an androidTest reflection fixture, verify its real hasGrantedMedia predicate, and remove injected state in finally/cleanup. They do not grant Android permissions or claim microphone/camera hardware coverage. Both allocation and publication races use bounded worker latches released in finally. The two callback tests use the actual view.webChromeClient with a counting synthetic same-origin AUDIO_CAPTURE PermissionRequest; they never accept the native media prompt or launch Android runtime permission UI. The handoff probe runs in Application.onActivityPrePaused, explicitly requires Lifecycle.RESUMED and synchronous deny/no pending/no prompt so ordinary paused-host refusal cannot mask the new gate. The pending probe uses actual product native consent and actual renderer-cancellation forwarding. All four require the owner's host callback/pending query integration and have **not run on an OS locally or in prior CI**.

The actual JS script's tenth Node transport-double test preserves NotAllowedError before begin ACK and after finish, clears its timer, ignores late success and allows retry. SDK36 focused compilation passes for product and unit/device sources with stub host/resources; no APK build or hardware execution is implied. Previous SPA commit `19cb32b8464832128817b9c0d6d0c98bc56778bd` remains unchanged; its API36 synchronization hypothesis still requires CI retest.
