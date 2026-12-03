# Mobile capability simulator audit, 2026-12-02

Owner requested exercising all listed mobile features before further iPad acceptance.
GitHub was selected: the shared Mac had about 2.5 GiB free internally, even though
the external APFS volume had about 102 GiB. No local Simulator or second device
runner was started. No live account, service invitation, credential, deployment,
or release is part of this audit.

## Fixed baseline

Product baseline: `b907dbf081020658a795d868b3b7da86f983e762`, 0.3.0 (305).
The physical iPad still has 304. The 305 iPad candidate's first attempt has a
retained failed synthetic-pairing UI case; its same-head second attempt is separate.
Neither a simulator run nor these audit changes qualify a physical installation.
The audit includes the explicitly described media inactive handling fix; fixture
and test changes are separated from that product change below.

Seven baseline GitHub jobs were requested with `large_only=true`,
`fresh_simulator=true`: iPhone 16 Pro Max / iOS 18.5 / Xcode 16.4.

| Scope | Run | Coverage boundary |
|---|---|---|
| ui-documents | 46898283691 | 12 native attachment/export UI methods |
| ui-browser | 46898290306 | 18 browser/WK/Files/CSV interaction methods |
| ui-notifications | 46898296662 | 6 notification/provider-speech/sign-in methods |
| ui-chat | 46898304242 | 24 native chat/voice/cancellation/follow-up methods |
| ui-workspace | 46898310782 | 23 browser login/profile/entry methods |
| ui-archive | 46898316929 | 20 history/archive/title methods |
| native | 46898324486 | Non-UI XCTest targets; source-specific failures/skips retained |

These are selected methods, not passes. The generic `BrowserSession`, native
chat, and synthetic model fixtures are not evidence for `BotWebSession` website
login, website uploads, OS speech recognition or hardware capture.

## New Bot website slice

`BotMobileCapabilityUITests` uses the actual `BotWebSession`, `BotWebSurface`,
touch recorder, download delegate and download manager. A strictly opted-in
DEBUG Simulator harness supplies local HTML with an HTTPS identity URL and a
nonpersistent WK data store. It does not provide TLS or an HTTP server. CSP
disallows connections, frames and form submission. It does not use a saved
service, vault, native token, invitation, or private WK API. Invalid fixture
arguments show a disabled screen rather than the normal application.

The initial eight UI cases require:

- incomplete opt-in cannot reach the normal app;
- actual native Files cancellation twice, same DOM identity and draft;
- actual Files selection, filename and all synthetic bytes read by the DOM;
- actual Photos source menu/picker cancellation, unchanged draft and DOM;
- actual WK blob download, exact bytes independently read from the saved file;
- actual tap starts generated WAV playback and reaches the HTML `ended` event;
- actual Home/activate and rotation preserve the same DOM and unsent draft;
- actual location permission denial returns PERMISSION_DENIED, not a timeout.

The harness directly hosts the production WK surface and forwards scene changes.
It does not exercise the normal service sheet or `BotServiceScreen` presentation,
and its selected-session closure is fixed for this single-session fixture.
File selection is not server upload; silent generated audio playback is not
audible output, speech recognition, microphone recording or a Bluetooth test.
Three additional cases exercise the actual website getUserMedia request through
native site consent and denial (camera and microphone separately), and the actual
product QR entry's unsupported-scanner fallback. Missing hardware/API or an early
WebKit refusal does not count as passing consent: these cases require the native
consent to appear and its denial to reach the JavaScript promise. They do not
grant OS capture or prove physical frames. The QR case cancels without a code,
service creation or website navigation.

A twelfth case requests real OS and WebKit location approval and compares the
callback to a synthetic coordinate set only on this job's owned Simulator.
Each location test resets only this isolated app's location authorization.
No actual user's coordinate is requested or logged.

The twelve-method slice is fixed at `13aa878698867a4a5ae296897fcec158cf4170ed`,
run `46904291964`: full xcresult independently decoded, 10 passed and 2 failed.
The incomplete-fixture launch failed because `TaskNotificationAppDelegate`
resolved the missing UI namespace before the closed disabled screen could
appear; the symbolicated crash identifies `TaskNotificationStore.swift:21`.
The Files selection test never selected a file: its local-destination labels
omitted the actual iPad 26.2 label `我的iPad`; recording shows the expanded
Locations section was then collapsed by the test. Neither is a server-upload
failure or a physical-device result. The follow-up bypasses notification/push
setup only for this DEBUG Simulator harness (including rejected opt-in), tests
four malformed launch configurations, and uses the observed Files label plus
a bounded wait for the next concrete destination. All twelve are selected
again because the app-delegate harness gate affects their startup. This is a
pending revalidation, not a replacement of the first failed receipt.

A separate four-method `BotMobileSystemUITests` slice follows
without cancelling that run: real asynchronous clipboard write/read of a test
string, actual website link sharing with system-sheet cancellation, video native
fullscreen entry/exit, and actual Photos selection verified by decoded pixel
dimensions/color, fixed at `89bb576b4b4d79733502ecd3d8894f78769c39b6`, run
`46909190636`. It continues independently of the twelve-method correction. Its disposable
Simulator receives a generated 37x19 PNG; the page embeds a generated purple H.264
video (no user media). No capture permission or product fullscreen preference is
changed to make these checks pass. Missing APIs or missing system UI are failures.
Clipboard readback is same-origin, not cross-app paste privacy acceptance. Share
cancellation is not delivery to another app. Photos decoding is not server upload.

All selected methods must run exactly once without skip for their fixed slice to pass. CI records
the exact source, logs, full xcresult, decoded summary and test tree.

## Feature acceptance map

| Feature | Independently inspected simulator result | Remaining acceptance |
|---|---|---|
| Camera photo/video | d367: actual OS denial reaches JS NotAllowedError; 7e4a: real OS approval, authorized status and nonempty live video tracks all ended on stop | Physical frames, hardware stop and website receipt on iPad |
| QR pairing | 13aa: real product QR entry shows unsupported-scanner fallback; cancel creates no service | Physical barcode detection and website exchange; 304 presentation stall remains |
| Microphone | d367: actual OS denial reaches JS NotAllowedError; 7e4a: real OS approval, authorized status and nonempty live audio tracks all ended on stop | Physical audio content, hardware stop and website audio receipt |
| Speech input | f798: six native voice UI cases use synthetic recognition; b907 provider speech also synthetic | Real microphone-to-recognition/provider result |
| Playback/TTS/fullscreen | 13aa: generated WAV reaches ended; f8a6: actual video play/pause, fullscreen entry, measured native media tap, native Close Button and actual WebKit exit, same DOM/exact draft | Physical audible output, AirPlay/PiP and native audio coexistence |
| Headphones/interruption | b907: five injected notification/route cases and six fake-engine playback cases | Wired/Bluetooth routes, competing-app interruption and hardware output |
| Location | 13aa: actual OS/WebKit denial and approval; approved callback matches simctl synthetic coordinates | Physical location accuracy and system location-service changes |
| Photos | 13aa: actual picker cancellation preserves DOM/draft; 89bb: selected image decodes to exact 37x19 RGB | Server receipt across three services |
| Files | d367: actual Files selection delivers all expected DOM bytes without submitting; 13aa cancellation separate | Cloud file providers, large files and service-specific handling |
| Upload | b907: generic BrowserSession real HTTP multipart fixture, 31 exact bytes | Bot website server receipt across three services; not interchangeable with generic browser |
| Download/export/preview | 13aa: Bot blob exact bytes; b907 native document UI 12/12; 5669: real Files exact CSV selection, preview/share/cleanup passes | Real service download and physical save |
| Share | f8a6: real navigator.share ActivityListView with usable Copy; popover cancellation returns AbortError and preserves DOM/exact draft | Receiving app delivery and service-specific sharing |
| Notifications | b907: actual OS permission/local banner and tap return/reopen/Settings roundtrip | APNs, remote push and exact service/chat routing |
| Clipboard/pair link | 89bb: actual same-page clipboard write/readback matches | Cross-app paste privacy and one-time website pairing |
| OAuth/windows | b907: generic browser login and external handoff cases | Bot OAuth/multiwindow; unintegrated external-action lifecycle patch remains blocked |
| Background/lock | 13aa: actual Home/activate and rotation preserve same DOM/draft; media lifecycle cases separate | Hardware stop, physical lock and process-death draft persistence |
| Network | 4512: explicit per-instance Simulator model 32/32 transfer/download contracts; real file modes/cleanup and synthetic URLProtocol HTTP, not OS encryption or TLS | Actual Wi-Fi/cellular loss/reconnect and no duplicate mutation |
| Keyboard/tablet | 5669: native synthetic history position/Latest/keyboard/reopen; 4fa6: three-language composer and two streaming methods; 593b: terminal-error/reading hold, keyboard dismissal/refocus and exact multiline draft retained | Website history, split view, physical keyboard |
| Multiple services | b907: real WK same-origin cookie/localStorage isolation; selector unit cases separate | Real website logins and process restart |
| Encrypted save/recovery | b907: AES14, pairing13, pairing-store5 and storage-recovery13 fault injection; 86e8: rename/pin/blocked send; 2a22: 1000th turn/relaunch; c750: LearningRun11/11 explicit reload | BrowserWorkspace recovery flow, physical faults and complete recovery UI |

The external-action patch `d7d5c34b` is intentionally not integrated here: its
same-document fragment/cancel recovery gap is unresolved. No result in this
audit erases that gap or the real 304 pairing presentation stall.


## Follow-up scopes after the first simulator results

The b907 ui-chat job 46898304242 reached its whole-job deadline after seven
logged passes, four logged failures and one additional started method. Its
interrupted xcresult cannot decode (exit 64); those are log observations, not
complete receipts or a 24-case pass. Six ChatVoice and two SelfConfiguration
methods had not started, alongside four other streaming methods. Follow-up
scopes explicitly select the unfinished cases, with a fresh full result bundle,
without repeating the already completed streaming/follow-up positives.

Three failures asserted that the busy Bot composer disabled typing. That
expectation predates ContentView's explicit busy follow-up field and
ChatSession.canQueueDraft: the product accepts drafts and only an explicit Send
queues the next turn. The updated three-language tests require the correct busy
placeholder, actual typing without submission or cancellation, Stop remaining
usable, no microphone while running, and preservation of that unsent draft after
Stop. Product behavior is unchanged. The separate terminal-error/keyboard layout
failure is still unresolved and is not included in that correction.

BotMobilePermissionUITests separately attempts actual OS camera and microphone
refusal after explicit product site consent. It supplies no authorization
answers. Missing permission UI or unsupported capture is a failed/blocked
capability, never a pass. These methods do not capture hardware or use personal
media. Only the disposable simulator app's permissions are reset.

The small audit workflow is now dispatch-only with a fixed selection list and
exact-once receipt checking. Bot/core, Bot/system, capture permission, native
voice/composer, and remaining chat scopes stay separate. The existing 69b9
Bot/core run remains fixed and is not cancelled by these additions.

### System presentation follow-up

89bb run46909190636: full independently decoded xcresult is 2/4. Actual
Photos selection decoded the seeded 37x19 RGB image in the DOM; clipboard
write/readback matched. Share did present the real ActivityListView and a
hittable Copy activity, but the test expected an iPhone close button. Its
retained iPad AX tree and screenshot show PopoverDismissRegion instead.
The corrected test dismisses only outside the measured actual popover and
still requires AbortError and the unchanged DOM/draft. It never sends to an app.

The video case stopped at VIDEO_LOADING before any playback gesture. It did
not reach fullscreen, and this is not evidence of a fullscreen product bug.
The follow-up uses a real Prepare button to play then pause before the second
fullscreen gesture; product playback policy stays unchanged. Actual playback
and WebKit fullscreen exit remain required. `system-recovery` selects only
these two failed cases. Source parse is not runtime evidence.

### Keyboard and CSV diagnosis

The b907 ui-chat job hit its total job limit; its xcresult has no Info.plist.
The official decoder cannot read it as a complete result. Separate read-only
zstd recovery of its original Data objects found the terminal-error diagnostic
JSON: ten polls had transcript/error/draft/attachment but no chat.send. The
matching failure AX contains an empty chat.draft and chat.voice. Product Bot
composer intentionally only offers send for a sendable draft. The test now
requires microphone for the empty draft and send for its four-line draft,
checks every additional present action, and retains the original viewport,
keyboard, return-control, timeout and error-visibility assertions. This is a
corrected stale expectation, not evidence that the geometry checks now pass.

`keyboard-csv` uses the original iPhone 16 Pro Max / iOS18.5 / Xcode16.4 cohort,
selecting only this failed keyboard case and the failed native CSV selection.
CSV behavior is unchanged; add real AX, application state and screenshots
before the UUID-folder tap and on failure to diagnose why the expected file
was not reached. Do not call that failure a storage or picker product defect
without the resulting evidence.

### Native history arrival ordering

b907 workspace run46898310782 logged 22/23; the sole failure expected a new
message indicator after scrolling away. The fixture released its response
15 seconds after send. The actual UI log has Send at 85.93s, keyboard Done at
100.93s, and swipe at 101.55s. It therefore did not establish that the reply
arrived after scrolling. This does not prove a product scroll defect.

The diagnostic native history case now explicitly opts into a held reply.
Only a complete isolated synthetic pairing/chat/history configuration can
select that control; it cannot select a live transport. The test verifies the
reply is absent, measures an actual older message, then releases the response.
The ordinary stream/refresh and unchanged transcript code must deliver it,
preserve the old row position and expose the new-message button. No timeout
was extended, no geometry assertion removed. The normal timed fixture is
retained as the separate long-history/relaunch control. `native-history`
selects these two UI cases plus the fixture argument/transport rejection test
on the original iPhone16ProMax/iOS18.5 cohort. This is a pending focused test,
not real website message or physical pairing acceptance.

### Xcode 16 package graph prerequisite

Audit run46916983392 failed before compilation: Firebase13.2.0 requires Swift
6.2, incompatible with Xcode16.4. No keyboard/CSV method executed. The audit
now uses the same `ci_simulator_project.sh` and fixed Firebase12.11.0 resolved
graph as the original iOS18.5 regression cohort; verification checks the graph
after build. Production/device Firebase13.2.0 remains unchanged. The queued
native-history run46921068246 was cancelled before repeating that known setup
failure; its replacement must carry the updated audit workflow source SHA.

### Actual Files selection and teardown follow-up

69b9 / run46912602449 is 10/12, not green. Complete xcresult shows all four invalid-opt-in launches reached `MOBILE_FIXTURE_DISABLED`; the sole failure for that method came from teardown requesting an app screenshot after the test had intentionally terminated the app. Inspect failure counts instead of `hasSucceeded` (which is still false during teardown); use a screen screenshot on an actual failure.

The other failure has actual iPad Files open in the app folder, the exact 24-byte synthetic file visible, and DOM `FILE_NONE`. The action tapped the filename StaticText, not the file thumbnail. The follow-up taps inside the exact file cell's thumbnail; original exact DOM bytes/document/draft assertions stay mandatory. This is a test interaction correction pending execution, not proof that uploads work. Only those two failing methods are rerun.

### Actual capture permission refusal requires timing diagnosis

f798 / run46915157665 executed both actual OS denial cases and failed 0/2 at the JS `NotAllowedError` assertion. Both complete AX snapshots instead show `CAPTURE_ERROR_AbortError`; the real system Don't Allow button had been tapped. This is not an unresolved promise or a missing OS prompt. The follow-up reads actual AVFoundation authorization status and records bounded JS request/blur/focus/rejection timings in the closed simulator fixture; it retains the strict result assertion. No fake OS callback, capture policy change or passing claim. An inactive scene calls the product stop-capture methods; whether this prematurely aborts the pending request needs actual timing evidence.

84b59515 Xcode16 runs46921582612/46921590095 resolved the pinned dependency graph, then both failed compiling the newly expanded nested invalid-argument expression in `BotNativePairingStoreTests:185`. No UI methods ran. Split the exact six inputs into individual typed-array appends; no vectors or assertions removed. This source compile correction must pass on the same Xcode16 graph before the two UI slices can run.

### Archive evidence and bounded follow-up

b907 run46898316929 attempt2 exhausted its job limit. Its downloaded ZIP matches the official artifact size/digest, but the contained xcresult has no Info.plist; the official decoder exits 64. Separate raw zstd extraction recovers videos and AX objects, not a complete result receipt. The 999-to-1000 case appended `Earlier page without model` to the deliberately preserved `Still responsive` draft. The follow-up asserts preservation, then uses the actual Select All edit menu before replacing it. The archive/relaunch/blocked-send assertions and 300-second limit remain.

Recovered failure videos show the A, Older and Archive delete rows visible in the inbox while the original label query fails existence or hittability. That query also admits the hidden `bot.chat.identity` header. Add actual candidate IDs/labels/frames, full AX and a screen capture on failure; do not change the row assertion or attribute this to storage from the video alone. `archive-diagnosis` runs the long-history case and two representative archive failures on the original Xcode16.4/iOS18.5 cohort. It is not the full cancelled suite.

### Capture inactive transition candidate

a2e7eb33 / run46924618895: complete xcresult is 0/2. Both actual AVFoundation denial assertions pass. Camera JS rejects with AbortError 7.011 seconds after request; the XCTest log places that before the actual system Don't Allow tap. Microphone likewise rejects after 3.824 seconds, before the OS refusal. This supports an interruption during the system prompt, not a failed refusal gesture.

The candidate changes only inactive handling from unconditional WK stop to the existing capture-state observer path: stop existing capture, and let KVO stop capture that appears while admission is inactive. Foreground admission still waits; background, leave, navigation, invalidation and late authorization remain fail-closed. A bounded DEBUG Simulator native event trace records scene/stop/OS-answer order without page data or identities. Release has no trace storage. The original two actual-OS tests retain their strict NotAllowedError and no-acquisition assertions; the same CI slice also runs the 14 WK lifecycle tests with injected OS answers, recorded separately. Syntax checks are not runtime acceptance. Physical capture, permission reuse and background hardware stop still require device evidence.

0e74963e / run46924158910 failed compiling the same nested invalid-argument expression already fixed in a2e7eb33; neither recovery UI method ran. A new execution must use the compile-fixed source.

a2e7eb33 / run46924630632: complete xcresult is 0/2. The keyboard failure screenshot shows the Done control visibly above the keyboard, although XCTest's combined readiness predicate timed out. The CSV failure screenshot shows a blank system picker sheet; it never exposed a Files route or selected data. These observations do not establish a missing app label or data loss. Keep failures pending further driver/system diagnosis.

## Chat controls and setup timing follow-up

The exact f79868c5 voice/composer run 46915219253 attempt 2 ran all nine
methods: the six voice cases passed with the existing synthetic recognition
driver; the three language/composer cases failed after Stop while waiting for
`chat.voice` with a nonempty draft and the keyboard already dismissed. The
production Bot composer deliberately shows Send in that state and exposes the
microphone again during editing. The focused follow-up checks Send and absence
of the microphone first, focuses the unchanged draft, then requires the enabled,
hittable, localized microphone and verifies that no extra turn was sent. It does
not clear the draft or change product controls.

In f79868c5 run 46915290659, the completion/archive and send-after-reading cases
reached their 300-second limit. The former observed the completed reply but had
not verified durable reopening; the latter had not sent its second prompt.
For only these two cases the existing UUID-isolated transcript fixture prepares
synthetic model settings in one launch, followed by a separate cold launch with
the existing strict streaming fixture. The flags are never combined. All reply,
scroll, notification, archive and reopening assertions and the 300-second limit
remain; this slice no longer counts as provider-form setup acceptance.

The a2e7eb33 keyboard/CSV run 46924630632 remains 0/2. CSV failed before its first
Files routing action: the exported screen was blank and the system log shows
DocumentManager's extension stayed in xpcproxy before exec until host teardown.
That supports a service-startup blocker for this run, not a CSV parsing or data
loss conclusion. The keyboard Done control is present in the captured screen;
the combined AX readiness query timed out, so the failing property still needs
an independent observation. Neither failure is converted to a pass.

## Stable observations for history and Files follow-up

The a2e7eb33 native-history run 46924624665 completed: the isolated transport
unit method and keyboard/relaunch history UI method passed; the incoming-reply
reading-position UI method failed by 55.33 points. Its `older` XCUI element was
selected from `allElementsBoundByIndex`, while arrival removes the first message
from the bounded 50-message page. The follow-up resolves the observed unique
message label before release and checks that exact identity and the unchanged
10-point geometry tolerance afterward. It logs label and viewport on both sides,
and requires keyboard dismissal before the reading gesture. This corrects the
measurement's unstable selector; only a new runtime result can determine whether
the product also moves the actual retained message. No transcript behavior changes.

Keyboard Done readiness now observes existence, enabled and hittable separately
with a recorded frame, preserving all three requirements and subsequent actual
Done taps. CSV keeps the UUID-only route and exact parsed-cell/share/cleanup
assertions; it recognizes the current app display name and uses the measured
thumbnail for actual Files cells instead of their editable filename label. The
prior blank DocumentManager startup remains a separate retained failure and is
not claimed to be fixed by route changes.

## Independently decoded capture and Files receipts

At d3675626224b71117fcb81d8a409e84f19192c37, run46929294910's complete
xcresult independently decodes to 16/16, with all expected methods exactly once:
two actual camera/microphone OS-denial UI methods and fourteen WK lifecycle
methods with injected authorization answers. The native trace records
system.denied before the JS NotAllowedError. The old a2 AbortError failures stay
in the record. This validates the inactive-prompt correction for this simulator
path, not granted capture, physical recording or hardware stop.

At that same head run46929304263 independently decodes to 2/2: actual Bot Files
selection delivers exact bytes to the DOM without submitting or losing the draft;
the other method rejects four incomplete fixture configurations. Neither is a
server-upload or live website pairing result. ZIP sizes/digests, full result
bundles, per-method trees and attachments are retained in their run directories.

## Archive diagnosis receipt and localized row selection

b95c21f1 / run46925992402 has a complete 0/3 receipt. Both row failures have
actual visible, hittable UUID rows: `Older、17:02、測試回覆：Older` and
`A、17:05、測試回覆：A`. The old regex only accepted an English comma;
for A it selected the hidden bot.chat.identity instead. Select only saved UUID
rows and accept the observed localized separator, keeping the exact title,
pin/rename, unchanged-turn and relaunch assertions. Product UI is unchanged.

The long-history case reached the 300-second limit after verifying the 999-to-1000
save and reopening, while entering the appended no-model refusal scenario. Its
overall result remains failed. Split that second scenario into an independent
1000-turn fixture with its own unchanged 300-second limit, actual Settings removal
of the synthetic provider, exact blocked draft, original first/last messages and
total, and Settings recovery action. Both methods must pass independently; the
fixture is not evidence that the successful save path was executed a second time.
The focused archive scope now selects four methods. No product storage, capacity,
scroll tolerance or refusal behavior is relaxed.

## Independently decoded native history receipt

5669a4bfe0a163b2899295469c056db8200c8036 / run46931500180 has a complete
3/3 receipt on iPhone 16 Pro Max / iOS18.5. The two UI methods verify the
same observed message remains within the original 10-point tolerance while
a held synthetic reply arrives, Latest reaches the reply, and the separate
keyboard/relaunch path restores the latest history. The third method verifies
the synthetic native transport opt-in/rejection contract. Original ZIP
4039244 bytes / SHA256 69af5ee9e8f8b6d9392e6dd726283889bb40dff86e314d1298886b54e6a118e7,
independent summary/test tree and all attachments are retained. The previous
a2 measurement failure remains; no native transcript product code was changed
for this rerun. These are native synthetic-service results, not the Bot website
history or physical-device acceptance.

## Remaining native baseline failures

The independently decoded b907 native attempt3 receipt has 36 failures in
1086 tests; it is not an all-green mobile suite. Thirty failures occur before
transfer assertions because the default store requires real Data Protection
metadata, which this simulator does not report. The existing explicit
DEBUG Simulator protection fixture is a separate model, not OS encryption.
No production initializer or data-protection check is relaxed in this audit.
The two old custom-scheme module bootstrap failures remain separate from the
classic IIFE and current cookie-based website product entry.

The other four failures are two LearningRun stale-snapshot expectations and
two generic BrowserWorkspace fault-recovery checks. The latter attempts a new
save after an uncertain save without reloading the encrypted vault. Current
BrowserWorkspace has no explicit reload flow and keeps its available flag
after save failure. This is a remaining recovery-flow gap, not evidence of
actual lost data, and the encrypted-vault reload requirement must stay intact.
Native transfer tests do not prove real network changes or Bot website
HTTP transfers. These failures remain required work for their own components;
they are not omitted or converted into mobile capability passes.

## Independently decoded composer, CSV, share and fullscreen receipts

`4fa6ca114f71eeaa8158fd1d8d53108fba778ac5` / `46930899041`: 5/5, no skips,
missing, unexpected or repeated methods. Original artifact 15635146469, 16,189,806
bytes, SHA256 `f73bf9a89c04762e094180d59dbf915c2a4cc1413ff79327a8abf6f2f1eb6386`.
English, Simplified and Traditional Chinese composer states, partial-to-completed
reply/archive, and sending after reading earlier text passed. These use native UI
and synthetic model streams; they are not website chats or live providers.

`5669a4bfe0a163b2899295469c056db8200c8036` / `46931494314`: 1/2. NativeCSV
selected the actual UUID fixture in Files, previewed its contents and completed
share/cleanup assertions. The keyboard/error case failed before its Return control:
the recorded 24 pt drag dismissed the keyboard, the viewport expanded and remained
at the tail. The screenshot and AX tree show the full failed turn, no keyboard,
and no Return button. This does not establish an earlier-reading hold or prove
a missing Return control after an actual stable-viewport scroll.

`4fa6ca114f71eeaa8158fd1d8d53108fba778ac5` / `46930905913`: 1/2. Actual Bot
navigator.share opened a usable ActivityListView; system popover cancellation
settled AbortError while preserving the DOM and draft. Video play/pause and actual
webkitbeginfullscreen were observed, but the expected native exit button was absent;
the screenshot shows fullscreen purple video and hidden controls. The test HTML
omitted `controls`. Fullscreen exit remains failed, not inferred from entry.

The follow-up requests standard video controls in the closed DEBUG Simulator HTML
and uses at most one tap on the verified full-width native media view to reveal
hidden chrome. It still requires the native exit button, actual WebKit exit event,
and original DOM/draft. The keyboard test separates drag-to-dismiss from a second
scroll with a stable viewport, requires actual displacement and Return, then checks
keyboard refocus/Done without losing that hold. An intentionally earlier-scrolled
tail may be outside the viewport; the complete error is required before scrolling,
after keyboard dismissal, and after explicit Return. Empty and multiline unsent
drafts run as independent cases under the unchanged 300 s limit. Original failures
remain recorded; this changes test sequencing, not transcript follow behavior.

## Explicit simulator transfer model follow-up

The baseline's 30 transfer/download failures stop at strict Data Protection
initialization on Simulator. The follow-up changes only those synthetic test
constructors to opt into the existing internal, per-instance DEBUG Simulator
model, with an injected clock for deterministic expiry. No public/default/device
initializer, `.required` policy, token path, operation or file lifecycle changes.
The private modes case retains actual 0600/0700, lease retention and cleanup;
physical Data Protection assertions remain on iOS device, not simulated metadata.
An additional case observes Simulator protection metadata and checks strict default
behavior before and after modeled stores. All existing bytes, quotas, cancellation,
401/403, sequence, symlink and owned-file cleanup assertions remain. A separate
32-method `transfer-contracts` slice will verify these contracts. URLProtocol is
synthetic HTTP, not normal TLS, a website download, real network loss or a physical
Data Protection test. The original 30 initialization failures remain recorded.

## Archive input observation

The completed `86e890bf` run `46932725716` full independently decoded xcresult
confirms 3/4: pin/unpin, rename/reopen, and blocked-send/settings pass; each selected
method completed exactly once with no skip. The remaining
999-to-1000 case stops before sending: the immediate AX draft read after typeText
was `Long history render pro` instead of the exact `Long history render probe`.
The failure screenshot `74CA91F4-0482-4B0D-A616-2CE9F78390E4.png` already shows
the entire requested string. This supports an input/AX timing difference but does
not establish its precise cause. It is not a publication or archive-loss finding. A bounded exact-value observation now follows
typeText; no suffix is retyped and no prefix is accepted. If the missing text never
arrives it still fails before sending. `archive-input` runs only this one scenario
under the original 300 s limit and retains every saved-turn/reopen/render assertion.

## Learning reference recovery expectations

The b907 native result retains two LearningRun integration failures. Their old
assertions require frozen references to stay usable after a vault.save exception,
and retry writing immediately when key access returns. That conflicts with the
existing LearningStore protection: stop further writes, revoke references, and
require a successful explicit reload before a new user operation.

The follow-up changes only these test expectations, retaining actual encrypted
file equality and adding key-map equality, blocked save/clear, failed reload,
old-reference rejection and successful reload/new-operation controls. It reruns
all eleven LearningRunAppIntegrationTests, including unchanged cross-instance
lease/dispatch and successful replacement lineage behavior. Product LearningStore,
EncryptedLearningFile and Keychain handling are unchanged. The fault is a synthetic
key-store read failure; this is not OS Keychain failure or a write-after-publication
fault. Local parse and plan checks are static only; GitHub runtime remains pending.

Two other b907 integration failures, BrowserSearch and BrowserSiteModes, remain
separate blockers: after a save failure the same vault requires reload, while
BrowserWorkspace only reports an error and offers no explicit in-place reload.
The tests expect direct rewriting after injected key access returns. Do not
silently reopen the vault in a test or weaken the reload requirement to claim
recovery: a product recovery action and corresponding lifecycle validation are
still needed. The old two custom-scheme module-import bootstrap failures also
remain separate from classic IIFE evidence.


## Native controls and keyboard hold follow-up

The complete `305b5a79` receipts remain failures: system `46934211474`
1/2 (share cancel passes, video exit fails), keyboard/CSV `46934213086` 2/3
(empty-draft keyboard/refocus and real Files CSV preview pass, multiline fails).
Every selected method completed once, with no skipped or expected failures.

Video playback and the actual WebKit fullscreen-began event pass. The native
fullscreen screenshot and AX tree show an 820x492 media surface at y344 in its
own window, but `media.isHittable` is false and no exit button is exposed yet.
The test stopped before the reveal tap. The follow-up identifies exactly one
native window containing that media surface and no WK page, validates its entire
frame, then taps its center once to request controls. It still requires a real
native exit button and the actual fullscreen-ended event, same document identity
and exact unsent draft. No JavaScript exit or hidden product state change is used.
This is a test-driver candidate, not evidence that native exit already works.

The multiline failure is **not** failure to dismiss the keyboard: the exported
frame observations and screenshot show keyboard=false, the four exact unsent
lines intact, and a reachable Return-to-latest control. The user drag entered a
reading hold, leaving the error below the viewport. Requiring full error visibility
in that intermediate reading state was incorrect. The follow-up preserves the
real drag, keyboard-off check, stable second-scroll displacement, control geometry,
keyboard on/off while held, exact draft/no-send assertions and full error visibility
before scrolling and after explicit Return. It no longer requires the tail to
remain visible while the user is reading older text. Production scroll policy and
all deadlines are unchanged. Both slices need new full runtime results.


## Independently decoded completed follow-ups

- `4512d119` / `46934390946`: 32/32 transfer contracts; explicit Simulator
  protection model and synthetic URLProtocol HTTP as bounded above.
- `2a224916` / `46934701102`: 1/1 999-to-1000-turn send, durable archive,
  process relaunch and earliest/latest traversal; 2,000 messages are preserved
  with at most 80 rendered AX message nodes. Synthetic model, no live website.
- `c7504831` / `46934874592`: 11/11 LearningRun integration methods, including
  failed-save disable/revoke, failed reload, blocked rewriting after key access
  returns, successful explicit reload and a new operation. Real encrypted file
  and fake key-read failures, not physical Keychain faults.

All three original xcresults, selected-method completion and full attachments
were independently decoded. Each selected method ran once with no skip or
expected failure. They are different fixed heads/scopes, not a combined product
pass. BrowserSearch/SiteModes recovery and old module imports remain failed.

## Actual capture approval extension

Two separate Simulator UI methods now attempt real OS approval after the
product website consent. They require actual AVFoundation authorized status,
nonempty live DOM tracks of the requested kind, and ended state after stopping
every acquired track. No fake permission response, WebKit capture override,
server upload, frame extraction or audio storage is added. Existing denial
selectors remain exactly the original two and retain their refusal assertions.

The fixed `7e4a5458881b6b39c165abe632ee6d837f277e7e` run `46936305828`
passes both methods (2/2) on iPad A16 / iOS 26.2. The original artifact's SHA/size,
complete xcresult, exact selected methods and all attachments were independently
verified. Camera and microphone each reached the real system permission UI,
authorized status, nonempty live tracks and ended state after stop. Neither
method injects an OS answer. This is Simulator behavior, not physical pixels,
microphone content, audible output or hardware shutdown evidence. The fixture
remains DEBUG+Simulator only with closed opt-in and CSP/network limits unchanged.

## Completed keyboard follow-up and fullscreen gesture blocker

At `593b8e3f6927dc68c5b2fcf7fa07e37503a94d58`, run `46935758092` passes
3/3 on iPhone 16 Pro Max / iOS 18.5: the two terminal-error keyboard methods
and actual Files CSV preview. Full original xcresult and attachments confirm
keyboard dismissal/refocus, a measured reading hold, exact four-line unsent
draft and explicit Return showing the full terminal error. This is native chat
and native CSV behavior, not website history.

The same head's system run `46935754011` remains 1/2: actual share cancellation
passes; video fails at the window filter count (zero), before any reveal tap.
The full screenshot and AX tree show the native fullscreen media surface;
they do not establish why the window-descendant query returned zero. The new
test-only follow-up removes that query, anchors one real tap directly to the
measured native media center and records the coordinate and pre-gesture tree.
It retains the actual fullscreen-began event, on-screen frame checks, real
native exit button, actual WebKit fullscreen-ended event, same DOM identity and
exact draft. No JS exit, product policy, timeout or unsupported-to-pass change
is introduced. This interaction still needs a new GitHub runtime receipt.

## Live capture during background and Files presentation

The next `capture-lifecycle` slice adds two methods with real Simulator OS approval
followed by a retained getUserMedia stream. It requires actual WebKit active
capture and nonempty live tracks before pressing Home (camera) or presenting and
cancelling the actual Files picker (microphone). After return it requires all
retained tracks ended, WebKit capture state none, the same DOM identity and exact
unsent draft. The page does not call stop() for this retained stream, nor does the
test directly call any native lifecycle or capture method. Native state readback
is read-only. The existing immediate-stop approval and refusal methods remain
separate and unchanged. The two existing actual-approval methods are also selected
as controls because this change extends their shared local HTML and state readback.

These are pending capability attempts. They test the combined Simulator OS,
WebKit and product lifecycle; they cannot attribute hardware shutdown to a
single callback, prove physical camera/microphone samples or stand in for
multi-profile switching. The closed fixture remains DEBUG Simulator only,
with no network, user account, stored media, private API or production gate change.

## Verified native fullscreen exit and share cancellation

Run `46941646783`, exact source `f8a621dbf9dd27377b587898c699e5cc1337445e`,
passes both selected methods once, with zero skips or expected failures, on
iPad A16 / iOS 26.2 Simulator. The original artifact is 1,147,684 bytes,
SHA256 `89faeab4464bd1a3bdb1004aa61bbcc0832d50b8628cf222fba824bbeda08fcc`.
Its complete original xcresult, method tree, logs and all attachments were
independently decoded and checked against the exact source and selected methods.

The real video interaction reaches WebKit fullscreen-began, taps the measured
media center at (410,590), exposes and taps the native Close Button, then reaches
WebKit fullscreen-ended. The final screenshot shows the embedded player again;
the assertions retain the same document identity and exact unsent draft.
The other method opens the actual activity sheet and cancels it, receiving
JavaScript AbortError while preserving the document and draft. No JS fullscreen
exit or injected OS response is used. Prior window-query/gesture failures remain
separate; this successful test interaction does not establish a fixed product
fullscreen bug. This is not physical audiovisual output or receiving-app delivery.

The live-capture lifecycle run is recorded separately below. Neither it nor
the physical iPad pairing flow is marked passed by the fullscreen result.

## Camera background receipt and microphone startup blocker

Run `46942469682`, exact source `6d96af306e3fe818405e4baea3bfc9faecf5be22`,
completed with three passes and one failure. The original artifact is 65,818,461
bytes, SHA256 `06204cc20ac2601b6ef842fb3865ad9fbd76aba43345c03cc4e8159018fa4d45`.
The complete original xcresult, exact method tree, logs and all attachments were
independently decoded; there are no missing methods, skips or expected failures.

The camera lifecycle method passed: real OS approval, nonempty live video tracks,
WebKit camera state active, actual Home/background and return, all retained tracks
ended, WebKit state none, unchanged DOM identity and exact unsent draft. The before
and after AX attachments independently show those states and the same document.
The page does not stop the retained tracks. Both immediate-stop camera and
microphone approval controls also passed on this head. These are Simulator OS and
WebKit observations, not physical camera imagery, recorded speech or attribution
of hardware shutdown to a particular app callback.

The microphone/Files method failed at its first `BOT_MOBILE_READY` query before
any microphone request or picker action. The query timed out while evaluating
snapshots; the teardown screenshot and AX tree show native harness controls and
a blank web view. This is an observed startup blocker, not proof of a microphone
or Files defect. A new `microphone-files` slice selects the unchanged failing
method and unchanged microphone approval control on a fresh disposable Simulator,
without the preceding camera/background method. Product code, HTML, assertions
and timeouts are unchanged. This isolation attempt is pending and does not erase
the original failure or establish its cause.

## Confirmed microphone/Files failure and native presentation candidate

Run `46951919580`, exact source `e9bb39723ab63b1ad62834313663c51521e1b9f3`,
completed 1/2 on iPad A16 / iOS 26.2 Simulator. The original artifact is
83,909,848 bytes, SHA256
`d74181d3fce4e768a12b70094fdf219175bb84cfaab80051eac643b521cebbf4`.
Its complete xcresult, both methods and attachments were independently verified.
The immediate-stop microphone approval control passed. The Files method now
reaches real OS approval, nonempty live audio tracks, WebKit active capture,
the actual system Files picker and Cancel. Its passive post-return JS read still
reports `HELD_audio_LIVE`; the required ended state fails. The same document and
exact unsent draft remain in the final AX tree. This is an observed Simulator
capture-lifecycle failure, separate from the prior blank-startup failure.

The native state label in that failure was last refreshed BEFORE Files, so it
cannot independently prove WebKit capture state or absence of scene callbacks
after Files. The next test also refreshes the native state and bounded event trace
before its ended assertion, keeping that evidence even when the assertion fails.

The candidate uses only public UIKit presentation properties. It checks whether
a presented controller obscures this particular web view, excluding a presented
host that contains the view. It rechecks synchronously at each permission admission
and observes the hierarchy every 100 ms while permission/capture is outstanding.
An observed cover cancels pending permission and stops WK capture without reload;
it does not replace WebKit's Files/Photos/camera picker, inspect private classes,
change requested file types, inject JS stop, or reset stored grants/credentials.
Polling is eventual and subject to main-actor scheduling, not an atomic
before-presentation hook or a bounded hardware shutdown guarantee. Other scenes,
OS permission reuse, iOS 17 and physical hardware still require platform validation.

The iOS SDK declares custom `runOpenPanelWith` at iOS 18.4; implementing it replaces
the default Safari picker and provides no public continue-default completion.
It would not by itself cover the owner's iOS 17.6.1 device, so this candidate keeps
the existing picker. References: [Apple WKUIDelegate](https://developer.apple.com/documentation/webkit/wkuidelegate/webview(_:runopenpanelwith:initiatedbyframe:completionhandler:)),
[UIKit presented controller](https://developer.apple.com/documentation/uikit/uiviewcontroller/presentedviewcontroller).

New focused `capture-presentation` scope selects 20 methods: 17 real-WK/native
presentation tests with injected OS answers, the actual microphone/Files lifecycle,
the actual OS approval control and actual Files exact-byte selection. The three new
native tests cover pending authorization cancelled by a page sheet, denial while
covered, a later fresh consent after dismissal, and a web view inside a presented
host versus another child sheet. These are pending tests, not receipts; iPad 304,
physical pairing, production services and the unintegrated external-action patch
are unchanged.

## Native presentation receipt and remaining Files control

Run `46959621743`, exact source `c33ddf23d1ebc27d663046e2271ae1b97bbbf054`,
completed 19/20 with no skips or expected failures on iPad A16 / iOS 26.2
Simulator (Xcode 26.2). The complete original artifact is 86,982,871 bytes,
SHA256 `38f74600ef0e335d521e722fb871abfac66358678f2f4409691265fa8cc9a8ba`.
The original xcresult, every selected method exactly once, logs and all attachments
were independently decoded and checked. The 17 WK/UIKit tests use injected OS
answers; their passes remain separate from the two real OS microphone UI passes.

The microphone/Files method now passes: OS Allow, nonempty live audio tracks and
WK active capture, actual Files picker and Cancel, ended retained tracks and a
fresh native WK capture read of none, unchanged document identity and exact
`Unsent capture lifecycle draft`. The post-return trace records presentation cover
and capture stop. The page does not stop its own tracks. This demonstrates the
combined Simulator/product path on this head, not physical microphone output,
an atomic presentation hook or a hard shutdown deadline.

The exact-file selection control failed before selecting a file. Its local-iPad
sidebar tap was inside the reported cell bounds, but the subsequent native Files
tree still showed Recents. Resolving the next destination query failed with a
remote AX element / Interrupted by waiter error. This is not evidence of missing
seed bytes, a wrong coordinate, corrupt storage or a successful upload. The same
unchanged head, assertions and timeouts are selected in isolated `bot-recovery`
run `46967524504` (two methods). Its subsequent independent receipt is recorded
below; it does not replace this failure.

The isolated run `46967524504` passed both methods exactly once on the same
`c33ddf23d1ebc27d663046e2271ae1b97bbbf054` source, iPad A16 / iOS 26.2,
Xcode 26.2, without skipped or expected failures. Its original artifact is
629,693 bytes, SHA256
`94c8e9e40530a721a1f6ac0e24a602c7a4b1b7fd39544750115ddaeef9fb475b`.
The complete xcresult, method tree and logs were independently decoded; the
passing attachment manifest is empty, so there is no separate screenshot proof.
`testIncompleteFixtureCannotFallBackToApplication` and
`testWebsiteFileSelectionDeliversExactBytesWithoutSubmitting` both passed.
The latter log records the native Files route through My iPad, the application
folder and the seeded file, followed by `FILE_EXACT_BYTES`, unchanged document
identity and exact unsent draft, with no download. This is actual Simulator Files
selection into a local BotWebSession page, not a real website upload or physical
file-system result. The earlier 19/20 run remains failed; the differing native
AX outcome has no established product root cause.

## Explicit browser-library recovery candidate

The generic `BrowserWorkspace` previously retained a save error but offered no
reload action after the vault required a successful load. Unlocking storage alone
cannot safely retry an uncertain save. The candidate keeps that vault protection,
marks metadata unavailable and offers an explicit read of the same vault. Failed
reads preserve the visible snapshot and keys; successful reads publish the saved
snapshot without replaying an edit, navigating a retained document or logging in.
The save-error text now describes an unknown outcome instead of claiming no write.

Reads and writes use the existing nonblocking exclusive lease. Before saving,
the disk revision must still match the loaded revision. Recovery waits for an
active borrower or task to finish, withdraws unclaimed page offers and rejects
sign-in confirmation work from before the failure/reload. Retained tab sessions
keep their DOM and cookies; sessions absent from the loaded metadata are detached
and cancelled. Initial load failures retain the same vault for recovery. This is
generic browser metadata, not BotWebSession/profile storage, credential repair,
Android encrypted-artifact recovery or a website login result.

New `browser-library-recovery` scope selects 17 methods: eight new fault-injected
workspace/encrypted-file cases, two existing search checks, two site-mode checks
and five site bookkeeping/sign-out checks. New cases include a write published
before key readback failure, failed initial load, a competing writer, invalid
input, a late sign-in task, an outstanding borrower and a real local WK document
with draft/cookie preservation. The two existing failure/recovery checks now
explicitly reload after unlocking; their original preservation assertions remain.
Key stores are isolated fakes and WK HTML uses a local HTTPS identity, not network
TLS. Syntax/resource/selector checks do not establish build or runtime success;
the new scope must be verified from its own exact-head CI receipt.

Run `46969735114` attempt 1 on exact
`aa9de1a32b7f00a4a35fcf63548fd8d61b995ad1` failed before a hosted runner was
assigned: runner ID zero, no steps, no artifacts, and GitHub's annotation reports
failure to acquire the hosted runner after multiple attempts. No application
build or test ran. Attempt 1 metadata and annotations were retained separately;
attempt 2 reran only the failed job on the same source, but also ended without a
runner (job `143794610599`, runner ID zero, no steps or artifacts). Both attempts
carry the hosted-runner acquisition failure and macOS arm64 capacity notice.
Neither is a compile or test failure; there is no xcresult to decode.

The subsequent dispatch-only candidate routes just `browser-library-recovery`
to the standard `macos-15-intel` pool. Xcode 26.2, iOS 26.2, the iPad A16 device,
17 selected methods and all timeouts/assertions remain the same; application and
test source bytes are unchanged. Every audit records the actual host architecture,
runner architecture and image version alongside the toolchain. Any resulting
Intel Simulator receipt must be reported independently of earlier arm64 receipts;
this change does not promise capacity or establish runtime acceptance. The
[GitHub runner reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
lists this standard runner, and its
[macOS 15 image inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md)
lists the selected Xcode and iOS Simulator runtime.

Run `46978745642` on exact `4bb9109cbe56f0b2222096854fffadd993372a90`
did acquire an Intel runner (recorded x86_64/X64, Xcode 26.2 build 17C52).
It failed during test compilation: five local bindings copied the fixture's
implicitly unwrapped workspace into an inferred optional, producing 54 member
access errors in `BrowserLibraryRecoveryTests.swift`. Simulator preparation and
execution were skipped; there is no xcresult and zero selected methods ran.
The original seven-entry artifact is 214,247 bytes, SHA256
`3e9b2ab4648da14485fb6662a326408689883163934c982d76ea2cd51368c168`;
its digest, CRC, source, toolchain and 17-method plan were independently checked.
The follow-up changes only those five test bindings to throwing `XCTUnwrap`.
All existing behavior assertions, product source, selectors and timeouts remain
unchanged. This compile fix is not a passing runtime receipt.

A separate automatic full-regression plan on that head rejected the newly added
`BotMobileCaptureLifecycleUITests` class because it lacked a shard owner. The
class is now registered in the existing `ui-browser` shard. The exact-coverage
guard remains in place, and class selectors include both capture methods without
adding a shard, excluding a test or changing the product. This inventory fix is
not evidence that the full regression or the pending browser recovery tests ran.

## Team bounded completion slice, 2026-12-03

The owner requested a team to finish the easiest roughly 30% of the remaining
nonphysical work. This is three selected work packages, not a measured percentage
of the complete product. Two agents work on separate fixture/test files; the
main line owns BotWebSession, application routing for the closed fixtures, and
the single combined GitHub validation scope. No new local runner, device,
service invitation, production login or release is involved.

1. External confirmations and download handoffs are bound to native service,
   profile, WebView, document epoch, visibility, selection and a monotonic
   deadline. Navigation/leave/background invalidate tickets before any OS
   handoff; stale results cannot borrow a newer confirmation. A fragment or an
   aborted navigation may not produce a public new-document commit. The app
   therefore offers explicit reload recovery after first warning to copy an
   unsent draft. Cancellation, URL equality and didFinish never restore trust.
   Only a new load's matched WKNavigation commit permits new actions; old tickets
   stay invalid. Query/fragment pairing data is not replayed. This deliberately
   requires reload, and does not promise transparent SPA navigation recovery.
2. A strictly opted-in local website fixture exercises long DOM content and real
   keyboard/scroll visibility through BotWebSession/BotWebSurface. It is not the
   HA/PaaS/Podman frontend, a real reply, or a server history assertion.
3. A separate namespaced fixture exercises same-origin web profiles through
   BotWorkspaceStore and persistent WebKit data stores, including actual process
   termination/relaunch. It must not seed or restore website state on relaunch,
   merge profiles by origin, or transfer the retained native credential.

The external download source policy is intentionally narrower: response-only
external downloads (including iframe attachments and own-origin redirects to
external files) have no public WK action/frame provenance and are refused.
Trusted main-frame HTTPS download actions retain explicit confirmation. This is
a compatibility limitation; full OAuth, multiwindow and all website download
formats are not complete in this slice. External callback tests count native
side effects without opening a real browser or downloading a remote file.

The earlier BrowserWorkspace recovery receipt is independently verified at
`b9011086af38fcb1a1922d88115054e3b2f1fe16`, run `46986928043`, 17/17 with no skips.
That is generic BrowserWorkspace encrypted metadata/local WK recovery and is not
substituted for any of the new Bot tests. All new team work requires a fixed-head
complete receipt before acceptance; syntax checks and source reviews are not
runtime results.

The first combined run `46997180096`, fixed `b5cbe1e62740f272e86bef4d8994a4195561c4b5`,
built successfully and returned 53 cases: 49 passed, 4 failed, no skips. The full
original artifact SHA256 was independently checked and the complete xcresult,
per-method tree, attachments and diagnostics decoded. It is not accepted:

- Recovery URL assertions rejected WebKit's canonical trailing root slash; the
  assertion now normalizes only an empty path and still compares the full URL,
  requiring absent query and fragment.
- The child/response test crashed in `WKNavigationResponse dealloc` / `CFRetain`.
  Its hand-created response subclass was invalid. The real delegate now unwraps
  response metadata into the same policy body; the negative test supplies that
  metadata without constructing a framework-owned response object. Policy and
  main-frame/source rejection assertions remain unchanged.
- Two reading cases retained every character but batch XCUI typing placed the
  newline early. Line/Return events now require exact native readback before
  continuing, without retyping or injecting DOM values. Passive before-focus,
  after-focus and per-input observations separate focus/viewport movement from
  typing. The original scroll-position and draft assertions are unchanged; a
  previously observed reading displacement is unresolved until the new run.

Both profile switching/relaunch UI cases passed in that failed run; they remain
part of the required full rerun. The separate source review confirmed that the
relaunch path does not reseed cookies/storage, and independently checks exact
native credential bytes and prior vault identity. It is not server-login proof.


The second combined run `47005336896`, fixed
`60feb85dd4730e78e49853174ff1c6180f260f01`, returned all 53 methods exactly once:
50 passed, 3 failed, zero skips. Its original 119,029,227-byte artifact has SHA256
`9a4b7849c7206ff7f838e77bedc72a04cff7229f011eb4c398885fe2a4efe9f2`;
full xcresult, per-method results, attachments and system diagnostics were
independently decoded. All 48 hosted/integration methods passed; UI was 2/5.
This is still a failed combined acceptance, not a partial green substitute.

- The process-relaunch case failed on the initial A-to-B-to-A switch before
  relaunch. System diagnostics show profile A's old WebContent terminated with
  `GPUProcessCrashedTooManyTimes`; the fixture consumed the replayed old failure
  before the new navigation's later didStart/didCommit. The revised fixture
  discards only subscription initial values, requires a new loading cycle and
  unique document marker, and synchronously rejects every newly emitted failure.
  It does not retry navigation, reseed website state or suppress product errors.
- Exact multiline typing now succeeds. Passive before/after focus observations
  independently show document offset 3566.5 to 4189.5 and code line 103 to 132,
  before typing. The keyboard case's reported failure was a remote AX query;
  the visible reading displacement is a separate unresolved product behavior.
  The next UI observation uses an actual coordinate tap inside a freshly
  verified, wholly visible and hittable textarea. It avoids XCTest element
  targeting that may add scrolling. This is a test-input distinction, not a
  claimed product fix. All original reading-position assertions remain.
  A proposed pre-focus script was rejected before integration because capture
  focus can precede a website handler that cancels the mouse event.
- The rotation case's official failure is its unchanged 180-second execution
  allowance. Its body continued through the functional assertions; later app
  termination also failed. Repeated geometry reads now use one public AX tree
  snapshot per observation, retaining real hittability, original position/draft
  assertions, lifecycle actions and time allowance. Passive focus event traces
  are bounded to 32 records and never change layout, focus or scroll.

The next combined scope retains the original 53 and adds two navigation-watcher
contracts (55 total). These added contracts are not trusted-tap, OS-permission,
physical-device or server proof.
