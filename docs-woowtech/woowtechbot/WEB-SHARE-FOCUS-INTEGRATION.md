# Website sharing and editable accessibility focus

This slice implements website sharing through Android's chooser and preserves
focused input during repeated accessibility clicks on two reproduced WebView
provider versions, with independent unmodified platform controls.
The integration branch starts at `92e4c080c3040ee52efe638662dc7ab036c0221c`.

## Acceptance

Sharing must start through the product `BotServiceActivity`, with a registered
service's isolated profile and a real WebView message callback. The selected,
visible top-level website and an explicit native confirmation authorize sharing.
Page-provided origins, generation numbers, or gesture flags are not native proof.
An old confirmation cannot launch after navigation, service selection changes,
backgrounding, or destruction. The chooser may pause the host; files already
offered to the chooser must remain readable for their bounded lease.

Test text/URL, image, and document payloads, cancellation followed by another
request, invalid iframe/oversize input, navigation/background invalidation, and
file expiry/cleanup. File grants are read-only. Opening the chooser is distinct
from selecting a receiver and from the receiver actually reading identical bytes.

Editable accessibility tests must call `ACTION_CLICK` on the original virtual
node and observe the corresponding DOM input focus. A test that uses
`ACTION_FOCUS` or JavaScript `focus()` instead cannot replace that assertion.
Keep independent touch and `ACTION_FOCUS` controls, textarea/contenteditable
composition, and non-editable button activation. InputConnection composition
does not validate a particular Chinese IME candidate UI or TalkBack speech.

## Reproduction and evidence

`.github/workflows/direct-web-share-focus.yml` builds the app and test APK from
one exact commit, then runs API 35 and 36 independently. The runner requires a
disposable GitHub emulator and the isolated package. The checked-in method list
must match executed methods; missing, duplicate, skipped, or failed tests cannot
produce a passing receipt. Each result records the commit, system image,
WebView version, individual methods, and problems.

Record new results separately from the earlier API 36 failures on both the
product and plain WebView. A successful new run will not erase those records.
No old simulator result, unrelated iOS result, or POCO result applies to this
new integration until it is executed on that source.

## Fixed observations before the combined run

Focus-only run `46996224435`, source
`d4a04e09bb58728887e543361512e3e44df0a34f`, passed 23 methods on API 35.
API 36 passed 19 and failed four: Chinese send-button exposure, non-editable
button activation, and two plain-WebView editable click controls. The app's
enabled accessibility-service list was empty despite UiAutomation reporting
spoken feedback. These results do not establish a TalkBack product failure.
The experimental editable-click shim remains in androidTest only; it is not
installed in the product WebView.

The next comparison explicitly enables a reader-like AccessibilityService in
the separate test APK, verifies Android reports that service to the app before
creating the WebView, and restores the previous settings afterward. Both the
product host and a separate plain-WebView activity retain the original DOM
focus, composition and button assertions. Two product methods also require the
real IME window to reappear after hiding it without blurring the editable node.
The service does not implement spoken output and is not TalkBack.

First sharing run `46997843196`, source
`21f5df27e24e4180a20f71278b9e56a646205670`, built both isolated APKs and passed
nine JavaScript tests, but stopped while compiling an older JVM fixture's
`Files.readString` call against Android stubs. Neither emulator suite executed.
The fixture now reads bytes explicitly without changing its assertion.

Combined run `46999421092`, source
`1175f17e24e098fba76d629f48d82357c569d519`, selects five sharing methods and
21 real-service focus methods independently on API 35 and 36. Build, nine JS
tests and 27 JVM tests passed. Each emulator passed four sharing methods
(copy, cancel/background, cross-UID CSV/PNG and descriptor expiry); the navigation
method failed an immediate post-load dialog assertion. All 21 focus methods
failed while writing the accessibility-service setting during setup, before
their WebView assertions. These are not focus results. The fixtures are being
corrected without weakening the assertions.

Independent review found that native Back through SPA history could leave an
approved share waiting to publish. The host now retires pending work before
Back and on history updates, preserving the committed document so a new share
can bind. A separate device method blocks the publication worker, presses native
Back, and requires cancellation, cleanup, no late chooser and a fresh share.
Run `47001925187`, source
`6289ad0455af93faf4aa20feb46517f9151b61e5`, passed all six sharing methods on
API 35. API 36 passed five; the new SPA method timed out waiting for native Back
to reach the previous history entry. The other navigation/negative-input method
passed on both. Nine JS and 27 JVM methods passed again on this source.

The reader-like service was successfully bound and visible to both processes on
this run. Product focus methods passed 12/15 on API 35 and 11/15 on API 36;
plain-WebView controls passed 5/6 and 6/6 respectively. On API 36, first editable
clicks and ordinary buttons worked, but repeating an editable click produced
blur/refocus and ended composition. Both IME reopen cases reached a visible IME
but failed the composition-preservation assertions. API 35 had an IME reopen
failure and three missing-visible-node failures across the two hosts. These
observations are being investigated; they are not passing accessibility results.

The next source uses `BotInputPreservingWebView` for API 35/com.android.webview
124.0.6367.219 and API 36/com.android.webview 133.0.6943.137. It intercepts only
repeat ACTION_CLICK on an enabled, visible, already input-focused editable,
keeping composition and requesting the native IME when hidden. First clicks,
noneditable nodes and other actions are delegated. The intercepted repeat does
not dispatch the underlying DOM click; arbitrary click-handler side effects are
not promised. All other provider versions use their original behavior.

The next run requires 40 device methods per API: sharing 10, product input 15,
provider delegation 9 and the existing plain-WebView controls 6. Four additional
plain-WebView repeat controls retain their strict assertions as diagnostics;
their failures are recorded separately, never changed into passes. Missing,
duplicate, skipped, malformed or incomplete diagnostic runs still block the
receipt. New JS boundaries pass 10/10 locally, the strict result parser passes
11/11, and the native location pending-query fake-host tests pass 14/14.

## Resumed run: exact 63cda0f1

[Run 47005980797](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47005980797),
source `63cda0f1a6d4e6f2ff084de5ce1b522ebce57430`, finished with API 35
**40/40 required methods passed** and API 36 **38 passed / 2 failed**.
Both APIs passed all nine share-host methods, the real descriptor-expiry method,
all nine provider contracts and all six initial plain-WebView controls.
Product input passed 15/15 on API 35, 13/15 on API 36.
The separate raw-WebView repeat comparisons passed 2/4 and 0/4 respectively;
their failures remain visible in the receipt and are not product passes.

API 36's two failing product methods are `focusedTextareaActionClickReopensIme`
and `focusedEditorActionClickReopensIme`. Both report the real IME visible after
the second click and unchanged DOM focus. An externally driven composition,
started while LatinIME was hidden, ends; the textarea then fails exact commit
and the editor fails the unchanged composition-boundary assertion. The visible
keyboard repeat-composition cases pass. This is **not yet a resolved failure**.
Do not claim all input checks passed or attribute the cause solely to WebView.

Two additional required methods now cover committed-draft hide/show followed by
new Chinese input. The original two hidden-composition stress methods and their
assertions remain required. No product behavior is changed in this diagnostic
increment. API 36 LatinIME primary source was saved for comparison; source
inspection alone does not establish which input callback caused the failure.
The new methods require a fresh CI execution; none inherit the old result.

Sanitized receipts and raw instrumentation are on the shared external disk at
`woow-android-build/evidence/share-focus-1203/63cda0f1/`. They include exact methods,
Android/WebView builds, service enable/restore observations and failure traces.
The Play port is a separate candidate and must run on its own head.

## Product and test boundaries

The sharing adapter is a product registration in the selected website's
isolated profile. It accepts bounded text/URL, PNG, JPEG, PDF, TXT and CSV
payloads after a native consent dialog. A chosen receiver and actual receiver
read are recorded separately. Temporary files have a 120-second lease, with
read-only URI access and checks on every proxy-descriptor read. It is not an
arbitrary-file sharing API or a claim that every receiver supports each type.

A page with prior camera/microphone permission (or Direct location permission)
must save its work and explicitly reload before sharing: the existing capture
cleanup would otherwise destroy its document when the chooser pauses the host.
The guard checks before allocation, before publication and before handoff, denies
overlapping pending permissions, and blocks new permission grants during handoff.
Four added native-precondition/callback methods verify this interaction; their
synthetic permission state is not camera or microphone hardware evidence.

The CI host uses local synthetic HTTPS-identity HTML. Its cross-UID test receiver
and system chooser are real Android components; its website session is not a
real service login. These isolated test APKs are not a signed user release.
No result applies to POCO, iOS, or the Play branch without separate integration
and execution on that source.

## Play port

The Play branch starts at `d56508987cb2bfc7a917a374ff7f011370cfc32b`.
Its isolated package is `io.woowtech.assistant.dev`; workflow
`.github/workflows/play-web-share.yml` uses Play/document test build switches,
10 JavaScript boundaries and 18 actual sharing-core JVM methods. Play preserves
its existing media lifecycle and geolocation rejection policy; Direct's media
permission reconfirmation is not silently ported by this slice. Source parity
checks and small SDK signature compilation are not APK or runtime evidence.
The first complete Play build and device results remain pending.

## Exact e746701a / Play adee9884 follow-up

Direct [run 47015742742](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47015742742)
on `e746701a6d88c1a2b398b3bdac49c53c2c633575` passed 41/42 required
methods on each API. Sharing 10/10, provider contracts 9/9, the original six
vanilla controls, both committed-draft reopen methods and both independent
native EditText diagnostics passed on each API. API 35 failed before
`contrastTextareaActionFocus` could act: the virtual document root had zero
children. API 36 failed the editor hidden-composition exact-commit assertion,
with final text `ㄋ你好`. Its composition had already ended before the pre-click
snapshot, so the unchanged-boundaries assertion did not establish a live
composition. This remains a failed test, not a demonstrated product root cause.

Play [run 47015173046](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47015173046)
on `adee98841bb886e76f9c1d1bdaf3d264175c8fd8` passed 42/42 required
methods on API 36 and 41/42 on API 35, with the same missing virtual textarea
before ACTION_FOCUS on API 35. All ten sharing methods passed on both. Play's
18 sharing JVM methods passed independently. These are separate Play results;
the Direct native EditText probe was not ported or counted as Play execution.
Both branches retain raw vanilla repeat failures in separate diagnostics.

The next fixture requires a live composition immediately before the click. It
waits for actual LatinIME `mInputViewStarted=false`, then drains the connection
handler and requests current renderer text state before injecting hidden text.
Insets visibility alone does not establish completion of keyboard dismissal.
[AOSP InputMethodService](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/core/java/android/inputmethodservice/InputMethodService.java#2682)
normally finishes composition when the input view ends; this source supports
the synchronization choice, not a claim about the cause of the recorded failure.
No composition is retried or repaired by the fixture. All original 42 required
methods and assertions remain; the precondition is stronger. SDK compilation
passes, but the new lifecycle condition still needs execution on the emulator.

The receipt-parser regression now also rejects class-level setup/cleanup
failures even when selected methods report success (13 local Python tests).
Sanitized exact-head receipts are checked in under
`coordination/evidence/android-share-focus-e746701a/` and
`coordination/evidence/play-share-focus-adee9884/` respectively.

The three reader-like WebView cohorts now bind the OS service once per class,
with fresh Activity/WebView/profile per method and service visibility checks
before and after each. Class teardown restores all saved settings even when
setup partially fails; cleanup errors remain failures. This removes repeated
service enable/disable transitions within a cohort without changing node/focus
assertions. The old missing-node failures remain recorded; this fixture change
is not yet a proven explanation or a passing device result.

Follow-up review requires the input-state query to return non-null (an empty
string is valid), and captures pre-click value/composition counts/boundaries in
one JavaScript snapshot. The lifecycle observation and handler query do not
prove that every cross-process callback has drained. A late finish still fails
the live precondition or the unchanged-boundaries assertion; it is never repaired
or retried into success. The snapshot and subsequent accessibility action are
also not claimed to be atomic.

## Exact 25033c44 / Play f86e18f3 results

Direct [run 47018987602](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47018987602)
on `25033c44cdca5546985f8b4ed129ee18fe1b2dfd` passed API 36 42/42 required
methods and API 35 40/42. The API 35 failures were `contrastTextareaActionClick`
and `repeatedTextareaActionClickPreservesComposition`, both before activation:
the native WebView was visible but its virtual document root had zero children.
Direct's sharing JVM tests passed 27/27; its native EditText diagnostics passed
2/2 independently on each API.

Play [run 47018990719](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47018990719)
on `f86e18f3323996f721ef19196c230cec1757546b` independently passed API 36
42/42 and API 35 41/42. Its API 35 failure was the same empty-root condition
before `repeatedTextareaActionClickPreservesComposition`. Play's sharing JVM
tests passed 18/18. Class-scoped binding did not eliminate the missing tree.

On both APIs in both branches, all sharing 10/10, provider contracts 9/9,
initial vanilla controls 6/6 and both hidden-composition/keyboard reopening
methods passed. Raw WebView repeat diagnostics still have separate failures;
no diagnostic is added to the required pass count. Exact method receipts and
13 source-file hashes are retained in the branch's corresponding coordination
evidence directory. None of these results establishes a fully passing release.

## Strict precondition results and the next empty-tree probe

Direct `2617fbaa3cff05a6a0eb9237c82257fa80ff8507`
([47020638275](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47020638275))
passed API 36 42/42 and API 35 40/42. Play
`f1f61e3187711b7d41b64d4cfb39909b960a2afa`
([47020706534](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47020706534))
passed API 36 42/42 and API 35 41/42. All three API 35 failures occurred before
the requested action, with a visible native WebView but an empty virtual
document root. All ten sharing methods passed on each API for each branch;
Direct's 27 and Play's 18 sharing JVM methods passed. Source hashes and exact
per-method receipts are retained separately for both heads. No missing-node
root cause or full release success is claimed.

The next test-only probe compares the failed live accessibility tree with a
separate public `WebView.onProvideVirtualStructure` Assist snapshot. It runs
only after the original readiness timeout and always leaves that timeout as a
failure. DOM layout is read once without URL, storage, text values or network;
only fixed fixture markers and bounded geometry/style enums are retained.
Async Assist children are awaited off the UI thread with a deadline and bounds.
Any nodes appearing after the probe are observational side effects, not a pass.

A separate positive-control cohort follows the original 42 required methods;
it requires Assist completion and both editable/button controls from the
Assist result itself, never the DOM counts. This adds one required method (43
total) without removing an existing assertion or warming the input methods'
WebView. The new probe and its positive control require fresh dynamic results
before their observations can be treated as validated evidence.

## Validated Assist observations on Play 99a1f393

Play `99a1f3935e994d0fedb2276eb88e1b7e9e6b2238`
([47024220029](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47024220029))
passed API 36 43/43 and API 35 41/43. The two API 35 failures were
`contrastTextareaActionClick` and `chineseCompositionAndReplacementReachTextarea`,
both before the requested input action. All ten sharing methods and the
18 sharing JVM methods passed.

The separate Assist positive control passed on both APIs. At both failed API 35
readiness checks, the DOM and its ancestors were visible without `aria-hidden`
or `inert`; the completed Assist snapshot contained two editable controls and
two buttons (13 nodes, zero pending async children, no truncation). The live
accessibility document root still had zero children before/after UiAutomation
cache clearing and after Assist collection. This establishes that the controls
existed in the rendered document while the live accessibility query omitted
them. It does not identify which host/provider/cache lifecycle caused the
omission, and collecting Assist did not repair these failures.

Direct `eda272b733b0137adcad33dd8807f83d2c442895` attempt 1 failed during Maven
HTTP 429 dependency resolution, before application compilation; its emulator
jobs were skipped. A same-head attempt 2 is separate and pending. The Play
result does not count as Direct execution.

The next differential cohort uses an unmodified platform WebView inside the
same BotServiceActivity, Compose layout, synthetic document and isolated profile
setup. The constructor choice requires DEBUG, the exact isolated test package,
the reserved fixture origin, an installed in-memory fixture and explicit native
test opt-in. Profile selection remains the first WebView call. Six original
initial touch/focus/click assertions run as separately identified diagnostics,
each with a fresh Activity/profile; they do not replace any of the 43 required
methods. Teardown clears the override even if setup or Activity close fails.
No pass is claimed for this new cohort until its own instrumentation results.

## Same-host initial comparison on Direct 77138d93

Direct `77138d9354326dc2cf39a3cbc0c24a1502986d79`
([47027461579](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47027461579))
passed API 36 43/43 and API 35 42/43 required methods. API 35 failed the initial
editable-readiness precondition of `committedTextareaDraftSurvivesImeReopen`;
Assist again completed with two editable controls/two buttons, while the live
root stayed empty. Both APIs passed all ten sharing methods and the separate
six same-host platform WebView initial-action diagnostics. Sharing JVM tests
passed 27/27. A six-method initial-action sample does not match the product's
17-method composition/keyboard workload and does not prove wrapper causation.

The next comparison keeps the product's original 43 required methods unchanged
and expands the separate same-host platform cohort to all 17 matching methods.
Platform repeat-click/composition failures remain failed diagnostic outcomes;
no expected failure is converted to a pass. An additional post-timeout window
identity observation is intended to distinguish another active window from
current-view data, without retrying the failed query or modifying the page.
Its interpretation must exclude unknown IDs and recognize non-atomic snapshots.

Play `e8515de8d28eabeb673482c7c833492dc4aecfad`, run `47027204329`,
attempts 1 and 2 both failed while resolving build classpath dependencies from
Maven Central (HTTP 429), before App compilation. Emulator jobs were skipped;
there are no same-head sharing/focus/vanilla runtime results. Filtered original
failure evidence is retained in `coordination/evidence/play-share-focus-e8515de8/`.
The next increment keeps the original 43 required cases and adds a matched
17-method same-host plain-WebView diagnostic plus failure-only window identity;
SDK36 helper compilation passed, not a full App build or device result.


## Fixed matched-workload results: Direct 95b5c768 / Play 5caf8afd

Direct `95b5c76856e0ee80e843e1fe54c011905f0b7595`
([47030445304](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47030445304))
and Play `5caf8afd9fbb00df1b547a78ee4b9f12c89e45fa`
([47030448263](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47030448263))
were executed independently. Both passed API 36 **43/43** required methods and
API 35 **42/43**. Direct failed readiness before
`repeatedTextareaActionClickPreservesComposition`; Play failed readiness before
`contrastTextareaActionClick`. Both retained an empty live accessibility document
root after UiAutomation cache clearing and separate Assist collection. Assist
completed with two editable controls and two buttons. At these observations the
attached, shown native WebView and active accessibility root had the same window
ID and focused host window. This excludes the wrong active window at the recorded
observation, not all possible lifecycle races.

The separate 17-method plain WebView cohort in the same host passed **12/17**
on Direct API 35 and **13/17** on Play API 35; API 36 passed **11/17** in each.
Direct's plain WebView independently reproduced empty-tree readiness failure in
`chineseCompositionAndReplacementReachTextarea`. The other plain-WebView failures
were the strict repeated-activation/IME lifecycle checks; they are retained as
failed diagnostics and never added to required passes. The empty-tree issue is
therefore not exclusive to the product provider wrapper. Its cause remains open.

Sharing passed **10/10 on each API in each branch**. Direct's sharing JVM run
passed **27/27** (18 current sharing core plus nine earlier-candidate methods),
and Play's passed **18/18**. This scope is synthetic pages, real Android chooser
and a separate-UID receiver; it does not establish live account login, hardware
media, POCO, TalkBack speech, or a complete Chinese keyboard interface. These
heads are not all-green release candidates. Exact method receipts, failure
observations and 22 source/runner hashes are retained separately.

The next test-only observation captures retained Chromium service-heuristic INFO
logs after an original readiness failure, correlated to the synthetic host PID,
process lifetime and a cutoff before the existing failure probes. It emits only
the exact eight boolean fields and numeric metadata, with bounded time/bytes.
Missing, rejected or truncated data stays unknown. The original 43 required
methods remain unchanged. The existing independent Assist control records the
same observation only after its assertions complete. A logged heuristic is
historical input to native AX mode selection, not an acknowledgement that the
renderer applied that mode or proof of a cache fault. Dynamic results for this
new observer are pending; production code and acceptance assertions are unchanged.


## Fixed service-state observation results: 676ac6a5

Exact `676ac6a5605c96da8e90ef274c7cc14f940e8f18`, [run 47033976042](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47033976042): API35 41/43; API36 43/43. API35 chineseCompositionAndReplacementReachTextarea and repeatedTextareaActionClickPreservesComposition failed before their input actions. API36 product methods passed17/17.

Sharing passed10/10 on each API. Unit counts remain27/27 for Direct (18 current core plus9 earlier candidate) and18/18 for Play, each independently executed. Same-host unmodified WebView again reproduced an empty accessibility document root on API35; completed Assist snapshots still contained the two editables/two buttons. No cache or wrapper root cause is established. Play observed historical screenReader=true/anyService=true/onlyPasswordManagers=false in both separate controls and one same-host failure, but the latter state was134661ms old. Other failure probes returned unknown exit_timeout. A retained historical state does not establish the current renderer mode.

All original failures are retained. The new observer did not change product code, signing, versions or acceptance assertions. Exact receipts, state observations and source hashes are stored in `coordination/evidence/play-share-focus-676ac6a5/`. No live login, hardware media, POCO or TalkBack speech is claimed.

Additional Direct API36 log inspection: the standalone vanilla button failure also exposed an empty live virtual document root (window168), unchanged after UiAutomation cache clearing. No button action ran. This is separate from the product17/17 result and from the API35 same-host observations.


## Bounded actual-service root comparison (dynamic result pending)

The next test-only probe queries the existing OS-bound reader service after an
original failure and all earlier diagnostics. It records only counts within the
expected app/window, then reads UiAutomation again. The non-atomic order is
explicit: the service query may warm provider state, so it cannot repair the
original failed assertion or alone identify the faulty component.

The test-APK service accepts only the API35+ disposable emulator's exact QA app
package/UID using public broadcast sender identity. Each request has a fresh
nonce, fixed native window and1200ms deadline; one worker remains occupied until
a pending Binder call actually returns, even after client timeout. No text, URL,
node actions, refresh, hidden API or extra permissions are used. The positive
control after the original42 methods now also requires the actual bound service
to observe both web editables and both buttons in the same native window.
Original product assertions are unchanged. SDK36 Java/Kotlin helper compilation
passed using cached dependencies and a host signature stub; that is not an OS
result. The retained-log process-exit allowance is500ms within the unchanged
1500ms overall capture bound; unavailable history still remains unknown.


## Bound-reader results: 185c3611, attempts kept separate

Exact `185c3611179822096d26a284ab798683435bc5b5`, [run47037619465](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47037619465): full build passed. Attempt1 API36 passed **43/43**, including product17/17 and the strengthened independent Assist/bound-reader control. Attempt1 API35 completed **23 passes/1 failure/19 missing** before adb reported the emulator offline. Its completed `contrastTextareaActionClick` failure and interrupted `committedTextareaDraftSurvivesImeReopen` both exposed empty live roots; the interrupted method is not counted as a completed failed method.

One failed-job-only rerun recovered API35 coverage: attempt2 job144023301155 passed **43/43**, including product17/17 and the strengthened control. Successful API36 and sharing JVM18/18 remain attributed to attempt1, not re-executed results. Sharing passed **10/10 on each API**. Artifact names repeat across attempts, so the retry was downloaded by unique artifact15687772392, created2026-12-03T05:08:10Z; `attempt-provenance.json` retains job/artifact origins and file hashes.

The same-source retry is not a product correction. Its independent same-host plain WebView diagnostic still reproduced a childless live document root in `repeatedTextareaActionClickPreservesComposition` (window270), with actual bound service observing zero editable/button descendants and separate Assist observing2/2. Earlier required failures remain unresolved; no claim of stable API35 accessibility or release readiness follows from the green retry. The positive control demonstrated two editables/two buttons through the actual bound service on each API.

Exact receipts and24 source/runner hashes are retained in `coordination/evidence/play-share-focus-185c3611-attempt1/` and `coordination/evidence/play-share-focus-185c3611-attempt2/`. Tests use synthetic emulator documents, OS chooser/cross-UID receiver, LatinIME and a synthetic bound accessibility service. They do not establish POCO, TalkBack speech, a complete Chinese keyboard UI, live login or hardware media. No product or permission changes were made for this observer.
