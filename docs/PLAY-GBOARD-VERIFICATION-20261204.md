# Independent Play Gboard verification

Initial diagnostics kept Play product source at `f76f3e722bad1f9ce66b74bcde251ae89d825e85`. The current experiment fixes the product viewport at `c61401664d9b3041e43879a2c1c0fa28050b5431`; earlier results remain assigned to their original sources. Debug host, signing and version configuration are unchanged.

The workflow builds the Play `woowtech` variant with `documentAcceptanceTests` and `devInstall`. The test APK requires `BuildConfig.PLAY_EDITION` and the runner admits only `io.woowtech.assistant.dev` on a disposable API 35 emulator. These APKs are emulator QA artifacts, not releases or POCO installation candidates.

`editing-and-emoji` selects four independent methods: traditional Chinese editing and the actual Gboard emoji panel, each in contenteditable and textarea. Each method uses a fresh AVD and the installed Gboard and TalkBack. The initial three Gboard helper files matched Direct experiment `e4c1d36370cc752d5e82803e5a98de3bfcd40ff1`; later diagnostic changes are recorded below. The Play fixture contains only the required Gboard support; it does not import that branch's native focus or host lifecycle experiments.

Clipboard is a separate, explicit cohort. Direct e4c1d363 run 47317251287 failed both clipboard cases: editor stopped at enable activation, while textarea reached history cleanup after delivery. Neither is a completed clipboard pass. Play clipboard has not been executed; no Direct result substitutes for it.

Receipts must bind the exact source, APK hashes, method, field, keyboard stages and four live TalkBack observations, followed by QA process shutdown and six restored settings. JUnit success alone is insufficient. Gboard language and history preferences live only in the disposable AVD; the workflow does not claim to restore its private application preferences.

UiAutomation issues the actions while TalkBack remains bound. This does not establish spoken output, TalkBack gestures, physical POCO behavior, live DOM composition activation, or resolution of the intermittent missing WebView accessibility subtree.

Local validation before dispatch: Play selector/admission 6, editing auditor 16, panel auditor 43, existing instrumentation parser 13; all passed. YAML parsing and `git diff --check` passed. Runtime compilation and cases require their own GitHub results.

## Fixed Play execution

Source `ca6abe9a9eb9e1f9207322e528cb6896b0101922`, [run 47319493820](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47319493820), produced three passes and one failure. The collector verified exact APK hashes, original instrumentation records, source-matched auditors, all four bound TalkBack observations, QA process shutdown and six restored settings for every method.

| Case | Job | Result |
| --- | --- | --- |
| Editor traditional Chinese editing | 144998566435 | Passed |
| Textarea traditional Chinese editing | 144998566467 | Failed |
| Editor emoji panel | 144998566603 | Passed |
| Textarea emoji panel | 144998566532 | Passed |

The textarea failure occurred at the first phonetic key: Gboard accepted one click, but the following snapshot reported `documentFocused=false`, one focusout, and no input. The previous DOM snapshot preceded a 24,630 ms language-quiet admission. No snapshot immediately before the key exists in that run, so the evidence does not establish when or why focus was lost.

The next diagnostic records DOM and native focus, IME visibility, interactive and keyguard state after language-quiet admission and immediately before the first key action. These sequential reads are not atomic and do not change focus, power settings or the existing assertions. Only textarea editing is selected with `field=textarea`; the three completed methods are not repeated. A later pass alone will not establish a fix for the earlier failure.

Local receipt: `~/.local/share/woowtech-mika/evidence/poco-share-input-20261203/play-gboard-ca6abe9a-summary.json`.

## Independent clipboard draft coverage

`clipboard-draft` selects two new methods, `actualGboardEditorClipboardDraft` and
`actualGboardTextareaClipboardDraft`. They require actual Gboard panel delivery
exactly once, five DOM observations, unchanged text/selection/input counters while
hiding and reopening the keyboard, the same WebView/document, owned Android
primary clipboard cleanup, and the existing TalkBack/QA/settings gates.

The new methods explicitly record `historyCleanupRequested=false`. They do not
operate Gboard history selection/deletion, cannot substitute for either original
clipboard method, and reject receipts that claim history cleanup. The old history
methods and their assertions are retained. Direct's unsuccessful history probes
remain unsuccessful; Android primary clipboard clearing does not establish that
Gboard's private history was removed. These synthetic cases require disposable
AVDs and are not intended for physical user devices.

The shared panel auditor now has 52 passing local tests, including method identity,
missing hide/reopen observations, refused/stale/repeated actions and forged history
claims. Play selection/admission 6, editing auditor 16 and instrumentation parser
13 passed separately. Runtime outcomes are pending until exact-head receipts arrive.

Play diagnostic source `64f068271ae08484785abacd729b4b3130ffc630`, run
`47322804245`, attempts 1 and 2 failed before Android test execution because Maven
Central returned HTTP 429. Attempt 2's build job `145013102799` also exhausted the
existing three build attempts. Duplicate stacktraces are not independent requests
or test cases. Neither attempt establishes a runtime result.

The next workflow restores one exact existing default-branch setup-java dependency
cache (ID `11347921349`, observed 2026-12-04) using the restore-only action. It does
not save new cache entries, alter Maven endpoints, broaden the pinned compiler
repository, change dependency versions or reuse built APKs. A cache miss remains
possible, and this change has not yet demonstrated recovery from 429.

`draft-and-textarea-diagnostic` builds once for the two new clipboard draft methods
and the still-unexecuted textarea pre-key diagnostic. The previously passed editor
editing and emoji methods are excluded. Every method retains a fresh AVD and its
own receipt. No product source or release signing/version configuration changed.

At `eadea88a89d0152aba99b11d0d00442426e6d498`, run `47327194376`, build
job `145021299868` logged an exact cache miss and exhausted all three existing
build attempts on Maven HTTP429. The three emulator cases did not start.

The fixed cache action computes its version from ordered path strings, compression
method and salt. The original single `/home/runner/.gradle/caches` path yields
`737c28244852a198222b369105e76acb7dc832e9466ecd37795cbc118173ec98`.
Adding `/home/runner/.gradle/wrapper` second yields
`5015d68fc48322bc962181073013e02b525502a4093566f767969e784014b308`, exactly
matching the observed cache metadata. The next workflow supplies both expanded
paths and requires an exact hit before building. It stops on a miss rather than
starting another uncached dependency download. The existing wrapper/compiler
verification and build retry bound remain unchanged. Matching the version does
not establish that all required dependencies are present or that HTTP429 is solved.

At `e2fefabe6307cff5af420323af040d8cf87726f7`, run `47329436070`, build
job `145028980120` restored the exact cache and passed the hit guard. The plugin
classpath resolved, but `:app:compileWoowtechDebugAidl` failed resolving nine
distinct application dependencies. No HTTP429 or retry occurred in this log.
No emulator method ran. A cached absence or repository mismatch is a hypothesis,
not an established cause.

`dependency-diagnostic` inventories only those nine public cache coordinates and
runs one `:app:dependencies --configuration woowtechDebugCompileClasspath --info`
report with the same repositories and verified compiler. It performs no refresh,
cache deletion, automatic retry, APK compilation or emulator work. Gradle can
finish a dependency report even with unresolved entries; a green diagnostic job
must never count as a successful build or Android method. Its artifact binds the
source and run attempt and contains only the inventory and resolution report.

## Completed dependency diagnostic and first three-case execution

At fixed source `755b73d0dc7e1fbe576387e0f4f6ceb34529ec01`, diagnostic run
`47330621368`/job`145033033047` found all nine coordinates absent from the restored
cache (no artifacts or descriptors). The subsequent dependency report downloaded
metadata from the official repositories and contained no FAILED entries or HTTP429.
This proves metadata resolution on that runner, not the earlier failure's cause.

The same source then ran `47331405209`. Build job`145035690220` succeeded,
including the exact cache guard, product-source guard, APK package check and local
receipt auditors. The three methods each executed once on a fresh AVD; all failed.

| Case | Job | Preserved failure |
| --- | --- | --- |
| Editor clipboard draft | 145038209105 | Refreshed, AX-focused enable action returned false before clipboard writing |
| Textarea clipboard draft | 145038209177 | Enable/reopen succeeded, then the single refreshed tile-paste action returned false |
| Textarea Chinese editing | 145038209103 | Document and native WebView focus were already lost before the first phonetic key |

All three exact method/APK receipts, four live TalkBack phases, QA process stops
and six-setting restores were independently checked. The textarea's owned primary
clipboard was cleared; the editor had not written it. No Gboard history cleanup
or successful draft delivery is credited to either failure.

The Chinese boundary narrows the failure interval: `beforeKeys` had document focus;
after22,615ms quiet admission, but before any phonetic key, `documentFocused=false`,
`focusout=1`, native `viewFocus=false`, while window focus, interactive state and
visible IME remained true and the device/keyguard were unlocked. The first accepted
key produced no input. DOM/native observations are sequential, not atomic. The
key cannot explain focus loss already recorded before its action; the cause within
that earlier interval remains unknown. No focus forcing or retry was added.

Local evidence: `play-dependency-755b73d0-summary.json`,
`play-gboard-755b73d0-build-success.json`, `play-gboard-755b73d0-summary.json`,
and `play-gboard-755b73d0-phonetic-boundary.json` under the existing evidence root.

## Passive host-focus timeline

The next textarea-only experiment records native global focus transfers, WebView
attach/detach and the exact host Activity's pause/resume from before the language
switch through the original phonetic-key assertions. Explicit markers bracket
the switch and first key. Records contain fixed class buckets, numeric IDs and
identity/state booleans, never view text, with64events/32KiB caps.

This observer does not request focus, invoke accessibility actions or add retries.
Its callbacks cannot throw onto the product main thread. Finally disables recording
and independently removes each listener, including the current root observer if
reattachment replaced the original, and unregisters lifecycle callbacks. Removal
failure remains a test failure without masking the original assertion. Partial,
capped or replaced-observer evidence is unknown, not a complete causal trace.

The new trace may separate native focus transfer from host interruption; the
existing source/read intervals cannot. Product source and the original keyboard,
DOM, editing and cleanup assertions remain unchanged. A later pass by itself
does not resolve the755b73d0 failure or establish a product focus fix.


At fixed `c05459a4637494607acbe61d8934e481946fe2d3`, run47334957544 built
successfully (job145047856544), then the one textarea editing method failed
(job145050987197). Exact source/APK/raw records, four live TalkBack phases, QA
shutdown and six settings restores were verified. The original failure remains.

The six-event trace was installed, bounded and removed successfully. Focus was
still on the same WebView after the language switch. At elapsed92665ms the native
global-focus callback reported old=WebView, new=null, while attached/shown/window
focus stayed true. Its bounded stack contains View.layout -> clearFocusInternal ->
notifyGlobalFocusCleared, reached via Compose AndroidViewHolder.onLayout. No host
pause/resume or WebView detach/attach was recorded in this interval. The first
phonetic action began about21.7seconds later, so it did not cause this earlier loss.

The [Android15 View source](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-15.0.0_r1/core/java/android/view/View.java)
checks focus eligibility after layout, including visible/enabled/focusable and
positive dimensions. This is a source-level hypothesis; the fixture did not record
size/eligibility at that event, and the public source revision is not asserted to
be the exact emulator implementation. The next passive trace records those numeric
properties, root IME/system insets and a bounded parent-geometry chain. It adds no
input, refocus, wait or retry. Product source is unchanged. Evidence:
`play-focus-timeline-c05459a4-summary.json` and
`play-focus-timeline-c05459a4-boundary.json` under the existing evidence root.


## Confirmed zero-height interval and viewport correction

At `461c9521f415c20fad8efe52c2360ab1ea91f4a7`, run47337673073 build145057112755
passed; textarea editing145060423767 failed with the original assertion. The exact
raw/method receipts, four TalkBack phases, QA stop and six setting restores were
verified. The bounded geometry trace showed WebView height133px with IME259px,
then height0px at the layout-triggered native focus loss with IME397px. Root size
stayed320x640, WebView visibility/enabled/focusable remained valid, and no host
pause or WebView detach was observed. Before the first key, height recovered94px
with IME298px, but focus remained false. This establishes a real zero-height loss
in this configuration, not a universal diagnosis of every accessibility failure.

Product commit `c61401664d9b3041e43879a2c1c0fa28050b5431` consumes Scaffold padding
before IME padding, bounds login/error/download notices to half the remaining
height with internal scrolling, and gives the WebView the remaining weighted
space. All notice text/actions, external-link checks and WebView lifetime keys
remain. There is no forced focus, document reload or input retry. The workflow and
receipt now pin this new product baseline. The original textarea editing method
and all of its functional assertions are unchanged. At `605c8fbcba9efb3bebd0fd6d385287afd7798427`,
[run47339970748](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47339970748),
case145068399566 passed once. The exact raw/APK/method, all Chinese stages,
selection/paste/real-key replacement, same-document draft hide/reopen, four live
TalkBack phases, QA stop and all six settings restores were independently audited.
The six bounded focus markers stayed focused, with page height157px then127px;
no global focus-cleared event was captured. This is the original failed
configuration now passing after the product correction, not a claim of universal
fix or TalkBack speech/gesture acceptance. Live DOM composition events were not
observed. Large text/landscape, notice scrolling and browser-confirm cancellation
still need separate coverage before product integration or release.
Receipt: `play-viewport-605c8fbc-summary.json` under the existing evidence root.

The unsigned-workflow fix `b2ca92e3471e902297cb8e5edf8c0957c3ca5f7c` passed7 offline
checks and actual brand tests in run47338975063/job145061685307, beyond the former
empty signing-path exception. That job then correctly refused absent Play Firebase
configuration outside a PR. It did not build a release APK. The independent GPL
job145061652774 failed on missing`app/src/main/assets/runtime/packages.json`; this
is a separate source-bundle blocker, not an input-test failure.

The GPL path fix `6fe01ab68b125c8d8e81b02f65aaba24d37d3975` copies the already
committed nonplay runtime manifest and keeps collection, license, SHA and lockfile
steps intact. An independent source-only workflow audit at `a69f652cde3432e30861c23c80da8853aa7f97b8`
([run47342238948](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47342238948),
job145072858789) succeeded; APK jobs were intentionally not requested. Source
archive inspection is separate from Android tests and does not resolve the missing
Play Firebase client configuration. No release or device installation occurred.

## Separate notice and remaining layout regression candidate

The new `playLoginNoticeScrollAndCancelPreservesDraft` method is a portrait-only,
API35 disposable emulator fixture with actual stock IME and an already running
TalkBack service. It seeds a labelled synthetic draft in HTML; it is not keyboard
input evidence. It must scroll the real native notice to its tail, reach the
browser action, cancel the separate confirmation once, preserve the same WebView,
document and draft, and observe zero instrumented-app startActivity attempts.
Seven bounded viewport observations and successful scroll events are required.
The passive ActivityMonitor is removed even on failure. No external confirmation
or real account/login is exercised. Receipt parsing has six offline tests,
including strict boolean cleanup and forward-then-backward scroll ordering.

The explicit `layout-regression` cohort selects six fresh emulator cases once:
textarea notices; editor editing; both fields' clipboard/draft; both fields'
emoji. The already passing textarea editing method is excluded. The source guard
still pins product `c61401664d9b3041e43879a2c1c0fa28050b5431`; added fixture code is
not a product focus workaround. At fixed404993620b1b44ed090d5028be76759c753ab99f,
[run47344202617](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47344202617)
build145079539075 passed. Independent exact-source/raw/method receipt review found:

- Editor emoji145082454725, textarea emoji145082454715 and editor clipboard/draft145082454937 passed. Each has four live TalkBack phases, QA stop and six restored settings.
- Textarea clipboard/draft145082454924 failed at its single paste-tile action returning false, after enabling/reopening the panel. The functional failure and cleanup remain recorded.
- Notice viewport145082454726 failed before any scroll action: 108 bounded queries did not find the expected scroll ancestor. Its last complete tree had22 nodes, but the original receipt lacks per-node metadata. The cause is unresolved; the selector and assertion have not been relaxed.
- Editor editing145082454685 stopped after language activation with instrumentation exit255 and no JUnit completion. QA force-stop/verification failed; six settings were restored. This is incomplete evidence, not an asserted product failure or a passing case. Earlier adb-offline boot messages do not establish the cause of this later interruption.

The next two-case `viewport-and-editor-diagnostic` cohort preserves the product and
functional assertions. Notice readiness adds bounded native node metadata (no
page/document text) with separate capture times; the runner records process
exit/byte counts and at most256KiB of crash-buffer output after nonzero exit.
No input/action retry, restart, focus repair or successful cases are added.
Diagnostic observation can affect timing. Landscape, enlarged fonts and physical
TalkBack remain separate outstanding work.


## Completed d832 diagnostic and explicit font-scale preconditions

At `d832c4cf210c775416f1011332473c9f661334fc`, run47347334819, build145090360232
passed. Editor Chinese editing145093026045 passed with its complete exact-source
receipt, all17 stages, four TalkBack observations, QA stop and six restored settings.
The prior404 editor interruption remains unresolved and is not erased by this pass.

Notice145093025939 failed again before a scroll. Its complete22-node metadata
shows the expected ScrollView with bounds(0,88,320,224), all three notice labels
inside it and visible, but no scroll actions and isScrollable=false. The WebView
retained height157. The fixture required overflow although content fit. This is
an invalid scroll precondition in that configuration, not evidence that a real
scroll was refused. No new product behavior is changed by this finding.

The new `notice-layout` cohort has two independent fresh-AVD methods:

- `viewport-fit`: system font scale1.0; all notice labels must fit inside their
  common native ScrollView, with zero scroll actions available or performed.
  Browser confirmation and Cancel each execute once, with the same document and
  seeded draft afterward. It has its own method and cannot count as scroll proof.
- `viewport`: system font scale2.0; the original scroll/cancel method still requires
  positive scroll range, at least one successful forward action/event, bounded
  optional backward actions, and all original draft/document/cleanup assertions.

Each instrumented view independently validates the requested font scale. The
runner restores the original system font_scale in addition to the six secure
settings, even on failure. The native ancestor selector recognizes the actual
ScrollView class independently of whether its current content overflows; scroll
execution still requires the specific action and positive event range. Schema2
receipts bind the method/scenario/font scale, so old receipts and the fit case
cannot satisfy enlarged-font scrolling. Seven local auditor and seven runner
checks pass; neither is Android execution. Landscape/physical TalkBack remain open.

At fixed `658a4bce4ed2f30a7f1b3d32e476d04930c7f24c`,
[run47352988461](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47352988461)
build145110075283 and both notice jobs passed. Normal-font job145113946482
verified fit and a single browser-confirmation/cancel pair without scrolling.
Font2 job145113946503 executed two successful native forward scrolls to147 then241
(max241), with real scroll events. Each retained all seven viewport/DOM states,
same seeded draft/document, zero external launches, all four TalkBack phases,
QA stop, six secure settings and the original system font_scale restoration.
Independent exact-source auditors accepted both raw receipts. This is2/2 specific
notice cases; the synthetic seed is not Chinese typing or physical TalkBack proof.
The earlier404/d832 failures remain above. Picker cancellation and ordinary
background return with this notice+IME layout are separate pending regressions.

## Picker cancellation and ordinary Home return candidate

The single `notice-interruption` cohort selects
`playLoginNoticePickerCancelAndHomeReturnPreserveDraft` on a fresh API35 AVD at
font scale1.0. It independently observes the native notice before and after the
actual IME appears, opens the real system document picker once, presses Back once,
and requires exactly one HTML file-input cancel event. It then presses Home once
and returns to the same Activity. Seven state observations must preserve the
WebView, document identity and explicitly seeded synthetic draft; paused documents
are not queried. File selection, media grants and unexpected activity launches
must remain zero. Cleanup and font/settings restoration are mandatory.

Six local receipt-auditor checks and seven selector checks passed. Android SDK
compilation and this new OS case are still pending. This fixture does not prove
keyboard typing, actual file upload, granted-media background behavior, real
account login, TalkBack gestures/speech or POCO behavior. The product source
remains exactly `c61401664d9b3041e43879a2c1c0fa28050b5431`.
