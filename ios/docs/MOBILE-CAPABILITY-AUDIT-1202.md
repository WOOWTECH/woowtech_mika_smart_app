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
Neither a simulator run nor these test-only changes qualify a physical installation.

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

| Feature | Simulator evidence to inspect | Remaining acceptance |
|---|---|---|
| Camera photo/video | 14 existing Bot WK media lifecycle cases use injected OS answers | Actual OS permission, camera frames, website receipt on iPad |
| QR pairing | Entry UI and parsed synthetic links | Real camera barcode detection and service exchange |
| Microphone | Existing Bot WK permission/cancellation checks | Actual recording and website audio receipt |
| Speech input | ChatVoice/ProviderSpeech UI fixtures | Real microphone-to-recognition/provider result |
| Playback/TTS/fullscreen | New real WK WAV ended event; native audio tests | Audible TTS, video fullscreen, native audio coexistence |
| Headphones/interruption | Audio coordination unit cases | Real wired/Bluetooth route and competing-app interruption |
| Location | New real WK denial and approved synthetic-coordinate cases, prior API/purpose-string check | Physical coordinate delivery |
| Photos | New Bot WK cancellation; native picker cancellation | Actual photo selection into each service |
| Files | New Bot WK selection/cancellation with exact DOM bytes | Service-specific selection, large files and provider access |
| Upload | Generic BrowserSession actual multipart fixture | Bot website HTTP/server receipt across all three services |
| Download/export/preview | New Bot WK blob exact bytes; native export/CSV UI | Server downloads, preview and actual user save destination |
| Share | Native sharing/data-lifetime tests | Actual website share sheet, cancellation and receiving app |
| Notifications | Native permission/local banner test plus push contracts | APNs entitlement, real remote push and correct service/chat return |
| Clipboard/pair link | Synthetic confirmation/validation UI | Actual paste privacy prompt and one-time website pairing |
| OAuth/windows | Generic browser login/external handoff | Bot website OAuth callback/multiwindow and pending-action lifecycle fix |
| Background/lock | New actual Home-return DOM preservation; media gate tests | Hardware capture stop, physical lock and process-death persistence |
| Network | Transport/cancellation tests | Real Wi-Fi/cellular changes, reconnect/no duplicated mutation |
| Keyboard/tablet | Native keyboard/history UI; new WK rotation/draft case | Website long history, split view, physical keyboard/obscuration |
| Multiple services | Bot WK cookie/localStorage isolation fixture | Real independent website logins and process restart |
| Encrypted save/recovery | Fault-injected encrypted-vault/Keychain tests | Physical OS faults and complete user-facing recovery |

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
