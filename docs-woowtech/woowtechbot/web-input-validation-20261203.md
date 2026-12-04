# Website input follow-up, 2026-12-03

This investigation has not established a general first-click fix or full TalkBack
support. The existing repeat-click workaround remains limited to explicitly reproduced
emulator provider versions; Google WebView 158 on POCO still uses the original provider.

## Fixed baseline results

Direct `2bac41cc2da0c892bcd8c6d1af4e749515a39b67`, run `47062048808`:
API 35 required 45/48, API 36 required 48/48.
Play `98a295c888d4d2547af7e97dc125195c655ece60`, run `47062045321`:
API 35 required 47/48, API 36 required 48/48.
All four sharing subsets passed 10/10. The failed API 35 input cases timed out
waiting for editable accessibility nodes. Independent plain-WebView comparisons
also retained failures and are not included in the required pass counts.

POCO at Direct `2bac41cc` (Android 15, Google WebView 158.0.8127.46):
two touch-first Chinese composition/replacement/emoji methods passed. A separate
plain-WebView control had both touch methods pass and both ACTION_CLICK methods
fail to focus the editable. These calls used ordinary UiAutomation, which suppresses
other accessibility services. They do not establish actual TalkBack behavior.
Native InputConnection composition is not the full Chinese keyboard candidate UI.
The owner app/data were retained; only a separate QA package was exercised.

## Independent initialization experiment

`BotWebAttachedNavigationDeviceTest` adds six strict diagnostic methods while the
original 48 required selectors remain unchanged. It defers the first unrestored
synthetic page until the WebView is attached and has nonzero size. Profile selection
remains the first WebView operation. The callback checks current selection and host
ownership before loading; detach and teardown remove pending callbacks/listeners.
The hook requires DEBUG, the exact QA package, the reserved invalid fixture origin,
an installed fixture and no pairing request. Real-site/release navigation is unchanged.

The recorded invocation count belongs to the scheduled callback; document readiness
is separately asserted. This is a controlled experiment, not evidence that calling
loadUrl before attachment violates Android's API contract or caused the failure.
New runtime results must be recorded against the new source head.

## Existing TalkBack, manually selected physical cohort

`BotWebExistingTalkBackDeviceTest` contains nine methods and is deliberately absent
from automatic CI selectors. The owner first enables TalkBack through normal device
controls. Run only the isolated QA package with `-e observeExistingTalkBack true`.
The test uses `FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES` throughout and requires
the exact Google TalkBack service, spoken feedback, window-content capability and
touch exploration before and after the WebView, including cleanup. Missing service
is a failure, never a skip or a switch to an emulator test service.

The fixture only reads accessibility/keyboard settings and checks they are unchanged.
It does not enable, disable, replace or restore a user service; the owner returns
TalkBack to their preferred state after testing. Logs contain booleans rather than
other enabled service names or settings. Even a passing run establishes native
accessibility actions with TalkBack running, not spoken output, TalkBack gestures,
or end-to-end website login/hardware behavior.

## Fixed-count first-navigation comparison (pending runtime)

The six attached-layout cases passed on each API/variant at Direct `16d5754e` and Play `00998bf7`, but the ordinary API 35 suites still failed one case per variant. This does not establish a first-navigation cause. `BotWebNavigationComparisonDeviceTest` now runs four fixed pairs for each of textarea ACTION_CLICK, contenteditable ACTION_CLICK and textarea ACTION_FOCUS: 24 trials per device, AB/BA/AB/BA order, fresh Activity/profile each time, one OS reader binding for the class. Both arms use the same guarded first-load callback; only waiting for attachment/nonzero layout differs. Original action/DOM assertions remain unchanged. Every failed trial stays failed, all trial records are emitted, cleanup failure stops the experiment. The 3 JUnit methods are independent diagnostics, not 24 independent product scenarios. No first-click repair or product navigation behavior is enabled by this experiment.

## Independent vanilla host teardown correction (runtime pending)

The plain WebView control previously sent a close broadcast without waiting for destruction. Its new test-only protocol waits for a posted acknowledgement after callback removal, receiver removal, detachment, WebView destruction and Activity destruction. The reply is bound to the launch nonce, actual Activity instance and a fresh close request ID. Early/configuration-change destruction is retained as failure and cannot be overwritten by a later reply. Each cleanup stage is attempted independently; a failed cleanup prevents more hosts in the same class. SDK Java compilation passes; this is not yet Android runtime evidence or an empty-accessibility-tree fix. The separate first-navigation experiment remains fixed at Direct `e7812795` / Play `4458bbbf`.

## Completed teardown and engine comparison

Direct `66217a90` run `47083419891`: API35 required46/48, API36 48/48;
Play `2f77de18` run `47083424694`: API35 45/48, API36 48/48.
All six basic/four repeat plain-host destruction acknowledgements completed per
API/variant. API35 fixed navigation trials were Direct20/24 and Play18/24;
both API36 arms24/24. Waiting for destruction did not eliminate missing subtrees.

The same Direct662 app/test APK hashes and API35 system fingerprint were independently
verified for stock124 (run47088430020) and public Chromium snapshot161.0.8199.0
(run47090839581). Snapshot setup verified the original APK hash/signature and every
non-signature payload entry before re-signing with the disposable emulator's public
AOSP development certificate. No physical device/provider was changed.
Stock: product17/19, vanilla5/6, first-navigation21/24. Snapshot: product13/19,
vanilla1/6, first-navigation24/24. Independent diagnostics retain all failures.
This is evidence of provider-dependent behavior, not proof of the suspected native
leaf-cache cause. Snapshot161 is not a production WebView or POCO158 result.

Snapshot vanilla failures contain visible editable nodes whose exact labels are in
SUPPLEMENTAL_DESCRIPTION_KEY. The control's legacy locator read only text/description/
hint. It now shares WebFocusNodeLabels with the product tests; no action or focus,
composition, IME, timeout, cleanup, or DOM assertions are relaxed.

Snapshot's six product failures separately reproduce repeated activation ending
composition/blur-refocus and keyboard/draft restoration failures. The compatibility
gate now includes only this exact API35/com.android.webview/161.0.8199.0 pair.
Adjacent versions, API36 with161, and Google158 remain excluded. The documented
tradeoff (intercepted repeat does not dispatch a DOM click) remains. This does not
change first activation or establish full TalkBack support. New-source runtime
results are pending; old failures are not replaced by a later passing run.

## Actual stock Gboard and failure-only diagnostic follow-up (2026-12-04)

The isolated experiment branch retains product `app/src/main` byte-for-byte from
Direct `1ed8f5fbbe88d599ae1f48366da7d2325b05ada3`. Its test IME is emulator-only;
this experiment APK must not be installed on POCO or other physical devices.

At `766e31bec3c5d27bb897b65b578fc1c56669b7ad`, run `47263010110`, two methods
passed with actual stock Gboard 14.2 and TalkBack 15 running on the API35 Google
Play emulator. A semantic Gboard N-key action started composition; repeated
editor activation preserved it. The separate period-key commit/hide/reopen case
preserved the committed draft. Neither method creates a manual InputConnection.
These are UiAutomation actions while TalkBack is bound, not TalkBack gestures,
spoken output, Chinese typing, or physical-device evidence.

At `5ed210c1b0886ae8fb18facf0d945640aef407f2`, run `47267686438`, settings
inventory failed while an accepted Languages navigation replaced the tree. The
incomplete snapshot was retained as a failure; no Add keyboard/language action
occurred. At `90d53e1c6c67f3a67543d396725537e51f8e229a`, run `47269178214`,
the new bounded navigation reader discarded incomplete snapshots, without
repeating an accepted action, and the settings/catalog method passed. The runtime
configured language was English (US)/QWERTY; the real catalog exposed its Search
control. Same WebView/document, empty draft and zero input/submission were checked.
Both runs stopped QA and restored the six captured secure settings.

The same `90d53e1c` build separately ran one JUnit diagnostic with eight fixed
fresh-host/profile editor-first-click trials. All eight passed and no failure was
eligible for the sham/title probe. This does not prove a fix or a title/cache cause.
The original API35 failures remain unresolved and their receipts are retained.

Next candidates use the textarea first-click path and actual Traditional Chinese
Gboard settings/key/candidate controls. Language configuration belongs solely to
a disposable AVD: restoring secure settings is not restoration of Gboard's private
language preferences. Setup search ACTION_SET_TEXT is explicitly separated from
keyboard actions in the WebView. Every accepted navigation/key action is single,
bounded, runtime-label matched; unknown/ambiguous controls fail with evidence.
Candidate tests do not establish support until their exact new-head receipts pass.

At `4eb1a4e5ec2e9fc3cb96ecd1f4d3d3cc337d0536`, run `47271282111`, the
separate textarea diagnostic also passed all eight trials, with zero eligible
failures. The Chinese candidate failed before any input: the settings search
returned the native label `中文 (繁體)`, not its English translation. Single
Search and setup SET_TEXT actions succeeded; no language was selected, no key was
typed. The original document returned unchanged, all four TalkBack phases passed,
and QA/six secure settings cleanup succeeded. This is retained as a failed method.

The next order-context contrast selects the original failing textarea method
alone versus the exact original first fourteen methods, in fresh independent
API35/default AVDs with the same APK. Default JUnit ordering is preserved and
validated from raw method starts. Predecessor failures or cleanup failures make
the comparison ineligible, never successful recovery. This checks execution
history as one factor; it does not isolate a particular predecessor or prove the
native leaf-cache hypothesis. The Chinese candidate separately accepts the
observed native Traditional label and still requires real key/candidate outcomes.

At `43e7e4b316471352bd7abcf694a2cd3459b0229c`, run `47272867052`, attempt1
failed at Maven HTTP429 dependency resolution; no OS methods ran. Attempt2 built
successfully. The isolated original target passed 1/1; the prefix arm passed12
and failed2: method13 `contrastTextareaActionFocus` and method14
`chineseCompositionAndReplacementReachTextarea`. Both failed before first action
with same-window empty live WebView subtrees; the APK hashes, provider, fingerprint
and initial keyboard environment matched between arms. All per-method reader
visibility and final QA/settings cleanup checks passed. The predecessor failure
makes this comparison ineligible for causal attribution, despite reproducing the
historical symptom. Additional IME observations in the experiment mean this is
not a byte-identical replay of the original 1ed/f76 test timing.

The same 43e attempt2 Chinese method configured the real Traditional/Zhuyin
layout and returned to the same empty document, but the active keyboard remained
English. No phonetic key was attempted. Its complete runtime tree exposed one
`Next language` control. The next candidate switches that control exactly once
and still requires actual phonetic-key and candidate admission; it does not
cycle layouts or inject Chinese through SET_TEXT/InputConnection. Configuration
and typing stage receipts now share one monotonically increasing sequence.
Fixture registry cleanup now propagates failures rather than discarding them;
registry absence is not proof that retired WebView profiles were physically deleted.

The next independent host-lifecycle diagnostic compares one fresh host with twelve
input-free setup/teardown cycles followed by the same original textarea ACTION_FOCUS
method. Each arm uses a fresh default API35 AVD and the same build artifact. Every
idle cycle requires an empty synthetic document, no focus/input events, no visible
IME at sampled boundaries, one created/destroyed Activity and one attached/detached
WebView, a unique profile, registry restoration and observer removal. A failed
predecessor stops the arm; the target is never retried or reclassified as passed.
The original 35-second editable wait and failure diagnostics remain unchanged.

Boundary samples do not observe all internal IME callbacks. This contrast varies
host/profile history and elapsed time together; a recurrence without prior input
would not identify a cache, Dialog, profile-deletion or product lifecycle root cause.
Passing both arms would mean only that this controlled sequence did not reproduce
the failure. New-source compilation and OS receipts are required before reporting
any dynamic result.

At `457e26eb831e8cb3b12edd09cfba719402be3fad`, run `47276370237`, attempt1
again stopped on Maven HTTP429 before compilation or OS cases. Attempt2 compiled,
but the single Chinese method failed at the first phonetic-key lookup, with zero
typing attempts. Its one `Next language` action exposed the real Zhuyin keyboard.
The complete runtime tree used spoken descriptions `讷`, `衣`, `三聲` at resources
`key_pos_2_1`, `key_pos_1_6`, `key_pos_0_2`, rather than the phonetic glyphs. All four
TalkBack phases, QA stop and secure-setting restoration passed. The next test-only
locator accepts these observed description/resource pairs and still requires
three single key actions, the actual `你` candidate, DOM delivery, repeat-activation
preservation and committed-draft reopen. This does not turn the failed run into
Chinese-input evidence or establish TalkBack gesture/speech support.

At `44b094aca78f2410a9815b475997ba35b8e81b4f`, run `47278888920`, the
cold original target passed1/1. All twelve input-free predecessors passed, but
idle12's original target failed before ACTION_FOCUS: the live reader and UIA
both saw the same-window WebView root with zero children; Assist still found
both controls. All13 Activity/WebView and registry/listener cleanups passed;
QA stopped and secure settings restored. Same APK/provider/environment checks
passed, so this is an eligible recurrence after input-free host lifecycles,
not a product fix or proof that profile creation is the cause.

At `9763dc12e4a76563467ffc1266c5eba0fba0a2c9`, run `47279394527`, all three
spoken-description/resource-bound key actions were accepted, but delivered
`su3` rather than Chinese. Two complete keyboard snapshots displayed
`正在等待下載語言套件...`. The actual `你` candidate never appeared and the case
failed; all four TalkBack phases and QA/settings cleanup passed. No Chinese
composition, candidate commit or draft reopen is credited to this run.

The next test-only candidate adds a pre-input, bounded public-UI observation:
validated Internet, the same Zhuyin keyboard and no download notice for three
complete samples, after at least20seconds and at most120seconds. No typing,
model injection, credential use or hidden Gboard preference change occurs in
this wait. A quiet UI is not proof of a downloaded model; actual candidate and
DOM assertions remain mandatory. The old key/candidate deadlines are unchanged.

The next `profile-lifecycle` cohort compares `idle12` (13 unique service/profile
pairs) with `reuse12` (one outer-owned synthetic service/profile across13 fresh
Activity/WebView lifecycles). Both run the same12 input-free predecessors and
unchanged target on fresh AVDs from the same APK. Schema2 additionally requires
null Activity savedInstanceState, exact profile/service counts and identity,
per-cycle registry restoration, and final outer-owner removal. The normal
fixture still owns/removes every service it creates; borrowing is restricted to
the exact emulator-only reuse method. No loaded profile is explicitly deleted.
A difference would implicate service/profile creation or retirement history,
not establish a provider profile limit or cache cause. Old schema1 receipts
remain interpretable; the new runner requires schema2 for current execution.

At `0043642f54ca9d3ad1c80186b452c38b753f1bc5`, run `47281555376`, the
public-UI quiet observation completed at22.878seconds with validated Internet.
Three real phonetic keys exposed Chinese candidates while the WebView remained
empty (no live DOM composition). The method still failed: the candidate locator
expected a bare `你`, but the complete keyboard tree exposed the unique actionable
spoken label `你好的你`. Four TalkBack phases and QA/settings cleanup passed.
The next locator accepts that exact observed label, still requires one actual
candidate click producing exactly`你` in the DOM, and preserves all repeat/reopen
assertions. The old failed method is not credited with candidate delivery.

At `c454d3dcc4cde94e6005dd4459d05c008dff9afd`, run `47282533636`, the
fresh-profile idle12 arm passed, but reuse12 failed before the original target's
first ACTION_FOCUS. All12 predecessors and all13 Activity/WebView cleanup cycles
passed in both arms. Same APK, provider and initial settings were independently
verified. Reuse used exactly one service/profile, null savedInstanceState each
time, and removed its outer-owned service at the end. The reader and UiAutomation
saw the same window57, with no editable/button descendants; Assist saw2 editable
and2 button controls and did not repair the live tree. Multiple profiles are
therefore not necessary for this recurrence. Fresh profiles are not a repair:
the earlier44b idle12 failure remains valid. This test has no product changes.

At `8a83edf62d02c08dfb485282075fe0682ea27f8e`, run `47283326889`, the
actual Gboard Traditional Chinese contenteditable method passed1/1 on API35
Google WebView124, Gboard14.2 and TalkBack15. Three observed Zhuyin keys and one
observed `你好的你` candidate ACTION_CLICK delivered exactly`你` with one DOM
input, zero submissions and no manual InputConnection or WebView text injection.
The candidate remained selectable after one repeated editor activation; hiding
the IME and one further editor activation preserved the committed text and events.
All13 stage receipts, four TalkBack-service phases, same WebView/document after
settings return, QA stop and six secure-setting restoration checks passed.
Gboard held the phonetic composition internally: DOM compositionstart/end stayed0,
so this does not prove live DOM Chinese composition. It is one contenteditable
workflow, not full Chinese textarea/replacement coverage, TalkBack gestures or
speech, or POCO acceptance. Gboard language preferences belong to the disposable
AVD and are not claimed restored. The earlier failed runs remain separate.

The next `native-lifecycle` cohort compares reuse12 with native12 using one shared
APK on separate fresh default API35 AVDs. Native12 owns one synthetic service,
disables it for12 Activity lifecycles, verifies a complete native hierarchy with
zero WebViews at both boundaries and after detach, then enables it once for the
unchanged target. Saved-state null, reader visibility, native Activity/decor
destruction, registry restoration and callback removal remain mandatory. Native
receipts require schema3; existing WebView arms retain schema2. A disabled page
can still query WebView feature support, so zero instances is not proof that the
provider was never initialized. Native and WebView arms also differ in UI and
elapsed time. This narrows history dependence only; it is not a product repair.

The `gboard-fields` cohort now selects the existing contenteditable method and
`actualGboardTraditionalChineseTextareaAndDraftReopen` on two separate fresh
AVDs from one APK build. Each starts from stock Gboard preferences and performs
the real Settings, Zhuyin key, candidate, repeated activation and draft reopen
flow once. Receipts identify `editor/contenteditable` or `composer/textarea`,
count input/composition events only for that field, and require the other field
to stay empty with zero input/composition events. The whole-document focusout
guard remains, and hide now verifies unchanged event counts as well as text.
The runner rejects a receipt for the other method. At exact source
`006917dd825b89e4815d48b805e3ced3cb6f0f5a`, run `47287410755`, editor passed1/1
in attempt1/source job144890273950. Textarea attempt1 stopped after the Zhuyin
configuration stage with instrumentation exit255, no method completion and no
confirmed QA stop; six secure settings were restored and the disposable AVD
was shut down. Its exact cause is unknown and the failed evidence is retained.
Only that job was retried: textarea passed1/1 in attempt2/source job144892912442.
Both successful methods have all13 stages, four TalkBack-service observations,
field isolation, QA stop and six-setting restoration verified. They use identical
APK hashes, image fingerprint, WebView124, TalkBack15 and initial settings.
Neither produced live DOM composition events; phonetic composition was inside
stock Gboard. These are actual keyboard/service emulator workflows, not speech,
TalkBack gesture or POCO acceptance. GitHub's carried-forward editor job is not
another execution, and the earlier8a result is kept separately.

The first native-lifecycle run `47285336344` at
`81bc94eefc1b24832bfdec7da558a9e746d89068` stopped in dependency resolution
with Maven HTTP429; no emulator methods ran. Its failure is preserved, and a
single failed-job retry was requested for that same head.

That head's reuse12 method ran in attempt2 and reproduced the first-readiness
failure after all12 predecessors; all13 cleanup cycles passed. Native12 in that
attempt stopped before instrumentation because the new AVD had
`show_ime_with_hard_keyboard=0`, while the fixed experiment requires1. Its
single job was rerun without rerunning the completed reuse method. Native12
attempt3 then passed the target and all12 predecessors/13 cleanup cycles. The
original source jobs are `144887952835` (reuse12/attempt2) and `144890031094`
(native12/attempt3), not GitHub's later carried-forward job entries. Their APK
hashes, provider, fingerprint and initial settings match. This supports further
investigation of WebView host history; different UI/timing and one comparison
do not establish a cause or product fix. Both earlier setup failures are retained.

The next `native-focus` cohort retains12 idle hosts sharing one synthetic profile
and the original textarea target. Only an original readiness failure invokes a
bounded diagnostic hook instead of cache/Assist/DOM mutation probes. On eligible
same-window childless observations it compares one native WebView `requestFocus`
with no focus request, with the same500ms quiet interval. Native focus, live
UIA/reader trees, document identity, DOM events and IME state are re-observed.
The original target remains failed even if controls subsequently appear. No
production focus fallback or provider-internal API is introduced.

At `43be793f2ddb5f440bf3107840bb920120d2e764`, run `47290778644`, both
original targets failed and both failure-only observations were eligible.
Sham job144900432439 and native-focus job144900432392 used identical APKs,
provider, fingerprint and initial settings. All12 predecessors and all13 cleanup
cycles passed, with final QA stop and setting restoration verified in each arm.
Both started with13 nodes, two WebView nodes, a childless document root and zero
editable/button descendants in UiAutomation and the same-window reader.
One native requestFocus returned true and changed native and DOM hasFocus to
true. After500ms, controls were still absent; the sham also stayed childless.
The same document/virtual root, hidden IME and zero input/focus/submission events
were retained in both. This rules out that one focus-only operation as a repair
in this experiment; it does not identify the provider cause. No functional
failure was rerun or reclassified, and no new product fallback was introduced.

The next `title-lifecycle` cohort puts the existing title-only/sham probe after
the same12 reused-profile hosts. Earlier editor/textarea fresh-host title trials
had zero eligible failures, so they supplied no title-update contrast. The old
helper also admitted only the editor label; new lifecycle selectors explicitly
admit their textarea fixture, with fixed pair0/position0 and separate opt-ins.
The single title operation changes only the existing title text node, preserving
the body; neither arm focuses an input or clears a cache. Same document, virtual
root, window, hidden IME, empty fields, input/focus counters and cleanup are
required. Title propagation and control recovery are recorded independently;
neither can prove a native cache cause, and the original target stays failed.

The first title-lifecycle run `47294553942` at `9c0afab5` supplied no eligible
contrast. The sham job144913249559 stopped before APK installation/instrumentation
because `show_ime_with_hard_keyboard` was0 instead of the required1. The title
job144913249542 passed its original target after all12 predecessors, so its
failure-only title probe was **not invoked**. All13 title-arm cleanup cycles,
QA stop and setting restoration passed. The passing case is not a title repair;
the sham is an environment-admission failure, not a WebView assertion failure.

The next `title-replication` cohort declares exactly two pairs (four fresh AVDs)
before execution. All four use one build artifact; Kotlin fixture/product source
is unchanged from9c0afab5. Each pair contains one sham and one title-update method.
Receipts, artifact names and collectors bind replica1/2 to exact source job IDs
and attempts. No outcome-dependent extra functional retries, no relaxation of
the keyboard admission check and no setting override are permitted. Each pair
requires matching APK/environment and eligible original failures before a title
contrast can be reported; other results remain individually visible and cannot
be selectively pooled into a successful pair.

At `e3d9f48754a9ac0c1b1e93afd15071e9ba8a41b8`, run `47296744981`, all
four predeclared jobs completed without extra functional retries. Replica1 sham
144920722100 and title144920721939 both passed the original target, all12
predecessors and all13 cleanup cycles, using matching APK/environment. Replica2
sham144920721902 also passed; title144920722038 stopped at keyboard admission
(`show_ime_with_hard_keyboard=0`, required1) before instrumentation. All started
QA packages stopped and their settings restored; the admission failure restored
settings without starting QA. No failure-only title probe ran in any job. Thus
there are **zero eligible title contrasts**, not evidence of a title repair.
The failed workflow and individual outcomes remain retained.

Independent upstream source review found Chromium commit
[`267c77ae086a81a106f28bbda243ac83de6b533e`](https://github.com/chromium/chromium/commit/267c77ae086a81a106f28bbda243ac83de6b533e)
adds `GetLeafMap().erase(this)` to the Android accessibility-node destructor.
The tested124 source lacks this erase and consults its pointer-keyed leaf cache
before its document-root exception. Teardown/initialization do not guarantee a
cache reset, while delivered children-changed events can reset it. Reuse of a
pointer containing an old cached-true value without an intervening reset is a
source-level hypothesis only: no native address, cached value or reset trace has
been observed in these OS receipts. That upstream commit also changes pruning;
a whole-provider upgrade would not isolate this patch. No shipped binary fix,
first fixed release or root cause is claimed, and no product DOM/focus workaround
has been added based on this hypothesis.

The separate `gboard-editing` cohort adds two new methods on fresh disposable
Play images, one for contenteditable and one for textarea, sharing one APK build.
After real Zhuyin keys/candidate commit `你` and the existing draft-reopen check,
one accessibility selection/paste replaces it with synthetic `您好🙂`. A second
selection covers only the first Chinese character; three real Gboard phonetic
keys and its candidate must produce exactly `你好🙂`, preserving the surrogate
pair and the unselected suffix. The test then hides/reopens the IME and requires
the draft, selection and input/composition counters to remain unchanged.
Read-only DOM observations check same-document identity and the other field's
zero events. The clipboard must start empty and its owned synthetic entry must
be cleared in finally, without recording or deleting unknown clipboard content.
Distinct selectors and strict editing-receipt validation prevent an old basic
keyboard pass or JUnit-only pass from substituting for these new checks. This
is AX selection/paste with real IME replacement, not a Gboard clipboard menu,
emoji-picker, TalkBack gesture/speech, or physical POCO test. No product source
changes or new title-probe retries are part of this cohort.

At `1cad1d5d737a0320a2a7d1848819627cb5fdac05`, run `47299996771`, both new
editing methods passed1/1 on their first execution: editor job144931809297 and
textarea job144931809254. Raw receipts were re-parsed against that exact source;
all17 keyboard stages, both candidate/key bindings, four bound TalkBack-service
phases and the six editing states passed independently for each method. Both
produced `你` → `您好🙂` → `你好🙂`, with final UTF-16 length4 and selection1..1;
hide/reopen preserved text, selection and event counters. Clipboard removal,
QA stop and six-setting restoration were verified. APK hashes, provider,
fingerprint, Gboard/TalkBack versions and starting settings match between jobs.
The new clipboard/selection flow does not use manual InputConnection or JS text
writes. These are Direct-source synthetic webpage checks on a disposable Play
image, not independent Play-build execution, system clipboard-menu operation,
emoji-picker, spoken TalkBack, gestures or POCO acceptance. The API35 missing-node
failure remains unresolved; this new passing cohort is not its repair.

## Separate stock Gboard panel candidates

The next `gboard-panels` cohort selects four new, independent methods: stock
Gboard clipboard and emoji panels, each against contenteditable and textarea in
its own fresh API35 Play AVD. It does not repeat the completed Traditional Chinese
cases. The public IME toolbar/picker must expose one semantic control, each action
is attempted once, and the resulting scalar/text must reach the same WebView and
field with an input event, closed composition and no unrelated field/submission.
Keyboard hide/reopen must retain text, selection and counters. No JS field write,
manual InputConnection, AX paste, coordinate fallback or outcome retry is used.

Clipboard input is the public Gboard history tile, seeded with an owned synthetic
clip after empty-clipboard admission. The owned history tile is deleted through
public UI and the system clipboard is cleared with ownership verification. Gboard
private preferences/history are confined to the disposable AVD; secure-setting
restoration is not private-preference restoration. Unknown public panel labels
fail with bounded runtime tree evidence. These are candidate tests until compiled
and run on their exact head; they do not establish TalkBack gestures/speech,
physical POCO support, or repair the unresolved API35 missing subtree.

At `abb123a8b1238f3a3800c603fa9824e1295491c9`, run `47304712552`, the APK
build succeeded, but all four panel methods failed on their first execution.
Both emoji cases accepted the Sticker Keyboard action yet never observed an
emoji tab; the retained regular-keyboard trees expose a dedicated `Emoji button`.
The editor clipboard case delivered exactly `面板測試🙂` once (one input event)
through the regular keyboard’s Paste item suggestion, not its history panel.
The attempted history long-click therefore failed
before cleanup/reopen verification. Its owned system clipboard was cleared. The
textarea clipboard case failed the existing host-reveal check in setup and never
entered panel input. All four jobs stopped QA and restored the six secure
settings. Three methods verified all four TalkBack-service phases; the setup
failure cannot claim the product-ready phase or any panel outcome.

The next source revision uses the observed dedicated emoji control and requires
the actual grinning-face picker target before insertion. Clipboard cleanup first
reopens the features menu and Clipboard panel, then requires the panel header
and owned tile before its single long-click/delete. These are explicit new
actions, not retries of failed clicks; delivery, cleanup and draft assertions
remain mandatory. The old four failures remain evidence and are not replaced by
a subsequent result. Product sources and startup-reveal checks are unchanged.

At `e7eaef465f103a3f6bbfe36e4b54912cad764190`, run `47307275564`, both emoji
methods passed their first execution (editor144956333216, textarea144956333244).
Exact-source re-parsing verified all three panel stages, five DOM states, four
bound TalkBack phases, QA stop and six-setting restoration. A single real Gboard
grinning-face tile action delivered `😀` with UTF-16 length2, one input and final
selection2..2; hide/reopen preserved text, selection and counters in each field.
These are Direct product-source checks with actual Gboard/TalkBack on disposable
API35 Play images, not independent Play-build or physical gesture/speech results.

Both clipboard methods failed at the tutorial body button: one ACTION_CLICK
returned false despite an enabled/visible node (editor144956333189 and
textarea144956333255). Neither wrote a clipboard item; service phases, QA stop
and secure-setting restoration passed. The separate next `gboard-clipboard`
cohort selects only these two methods and uses the actually observed header
toggle (`Turn on clipboard.`). It must observe the enabled panel before input.
Paste/long-click/delete each require the actual Clipboard text header and enabled
toggle state in their pre-action tree; a regular-keyboard suggestion is rejected.
Cleanup first observes the actual location and reopens through the public menu
only if the panel has returned to keys. Unknown labels/states fail, and every
action remains single-attempt. Earlier failures are retained.

The clipboard-only `da73b9ebbb085898825ce9fc29d7846c3f0fff55` run `47309703273`
compiled successfully, but both selected methods failed before clipboard writes
(editor144965504647, textarea144965774743). The single native header-toggle action
returned true; the next bounded tree showed regular letter keys and the Clipboard
toolbar, so enabled-panel observation failed. Four service phases, QA stop and
settings restoration passed for each method. This does not establish that opt-in
was applied. The next source adds one explicit toolbar reopen after optional
opt-in, requiring the prior panel header to be absent before clicking. The enabled
panel assertion remains mandatory; neither the toggle nor the failed assertion
is retried. Passed emoji methods remain unselected.

Run `47311786749` at `445f37223f62d29ca36ebe41ba6008288caf895e` compiled, but
both clipboard methods failed before writes. Editor144971901486 refused the
single header-toggle action. Textarea144971901563 accepted the toggle and toolbar
reopen; its actual enabled panel exposes `Turn off clipboard` without a period,
so the candidate's punctuation assertion was wrong. Both preserved full service,
QA stop and setting-restoration evidence. Next source pins that observed label
and refreshes action/label/panel-guard nodes immediately before a clipboard
action, requiring unchanged package/window/control identity, visibility, enabled
state, child count and action list. A stale/refused control still fails without
action retry; this adds observability, not a claimed product or Gboard repair.

Run `47314383811` at `418274c55ebc16b6e9f63fdd0e16ad520db7372d` built
successfully; editor144981355161 and textarea144981355175 both failed at the
single native header-toggle ACTION_CLICK. Each refreshed the source, target and
panel header with unchanged identity (`matched=true`), but the action returned
false before clipboard writes. This does not support attributing these two
occurrences to a node that failed the refresh check. All four bound TalkBack
phases, QA stop and six-setting restoration passed per method. They remain failed.

The next candidate adds one separately recorded ACTION_ACCESSIBILITY_FOCUS on
that exact native header control, then requires the same labelled control and
action target to report `isAccessibilityFocused=true` before its one activation.
It never retries a rejected click or calls application `requestFocus`, and changes
no product code. This tests a different accessibility action sequence; it is not a
claim that Gboard requires this sequence or that TalkBack gestures/speech work.
The [Android action reference](https://developer.android.com/reference/android/view/accessibility/AccessibilityNodeInfo.AccessibilityAction#ACTION_ACCESSIBILITY_FOCUS)
defines this action as giving accessibility focus to a node. Additional phase
markers distinguish later DOM delivery, deletion checks and hide/reopen failures
from the previously successful panel action. After opt-in, a bounded observation
distinguishes an already enabled panel from the known toolbar outside the panel;
only the latter causes one reopen action. Unknown state fails. New runtime
results are still pending.


At `e4c1d36370cc752d5e82803e5a98de3bfcd40ff1`, run `47317251287`, both
clipboard methods still failed. Editor144990578713 confirmed accessibility focus
and refreshed identity, but its single native enable CLICK returned false before
any clipboard write. Textarea144990578706 enabled/reopened the actual panel and
its owned tile delivered exactly `面板測試🙂` once (UTF-16 selection6..6, inputs1,
no field/document blur, other field empty). Its later history-tile LONG_CLICK
returned false. History deletion and draft hide/reopen were never reached, so
this remains a failed full case. Finally cleared the Android primary clipboard;
that does not prove deletion of Gboard history. Both retained all four bound
TalkBack phases, QA stop and six-setting restoration.

The next diagnostic records one bounded read-only input-method tree after a
refused action, without another action or converting the original failure into
a pass. The current receipts contain only pre-action trees; they cannot tell
whether Gboard changed screen despite returning false. This is not a product
fix. Completed Direct emoji/editing cases are not selected again.

Independent Play product-baseline verification is now committed at
`ca6abe9a9eb9e1f9207322e528cb6896b0101922` and dispatched as run47319493820.
It uses the actual Play variant and isolated `io.woowtech.assistant.dev`, with
an explicit `BuildConfig.PLAY_EDITION` assertion. Four new Play methods cover
editing and emoji in each field; no runtime result is yet credited here. The
Play baseline remains `f76f3e722bad1f9ce66b74bcde251ae89d825e85`, with no product,
debug-host, signing or version changes. Its six selector/admission, sixteen
editing-auditor, forty-three panel-auditor and thirteen existing result-parser
checks passed locally; these are offline checks, not device cases.

At `5c2d0038123acf4297cffff9605594a25eb9692a`, run47320606001, clipboard
editor145001685442 and textarea145001685339 both failed at `delete_owned_clip`.
Both had enabled the panel, pasted the owned text once and accepted one later
LONG_CLICK. The following bounded observations saw ordinary letter keys, not
the enabled clipboard panel; the ordinary Delete key (`key_pos_del`) was never
activated. No post-refusal receipt was produced because no action returned false
in these two methods. The last DOM sample precedes LONG_CLICK, so it cannot
establish that action's effect. History deletion and hide/reopen remain unproved.
All four bound TalkBack phases, QA shutdown and six restored settings were
individually verified. These are still two failed methods, not clipboard passes.

The actual `clipboard_reopened` trees in both methods exposed the enabled
`Open edit menu` control, resource `key_pos_clipboard_edit_and_add`. The next
test starts from this observed control and requires new tree/DOM evidence before
performing any selection or deletion. It must never reinterpret ordinary Delete
as history deletion or substitute primary clipboard clearing for history cleanup.
Only one field is selected to inspect the common menu; this does not award the
other field a result.

This next candidate is intentionally inventory-only: after one exact edit-menu
activation it captures a bounded transition tree and DOM, then terminates with
`clipboard_cleanup_diagnostic_incomplete`. It performs no selection or deletion.
The original complete-case auditor remains unchanged and must reject it, even
if history-success booleans were forged. It is not a product acceptance run or
a completed cleanup implementation. The new offline negative case brings the
panel auditor suite to 46 tests; selector/admission remains eight.

Play `ca6abe9a` run47319493820 independently completed three passes (editor
Chinese editing and both emoji panels) and one failure (textarea Chinese editing).
All four methods retained verified TalkBack, QA shutdown and settings restoration.
The failed method saw document focus lost after the first accepted phonetic key,
but its previous DOM sample preceded 24,630 ms of language-quiet admission.
Play `64f068271ae08484785abacd729b4b3130ffc630` run47322804245 adds a read-only
pre-key focus/power/keyguard boundary and selects only textarea editing. Its
runtime result is pending; no later pass alone resolves the earlier cause.

## Clipboard draft flow is a separate method

`actualGboardEditorClipboardDraft` and `actualGboardTextareaClipboardDraft`
exercise actual Gboard clipboard-panel insertion followed by keyboard hide/reopen
and exact draft, caret and event-counter preservation. Their distinct
`clipboard-draft` receipts explicitly set `historyCleanupRequested=false` and
cannot claim Gboard history deletion. Android primary clipboard cleanup, four
bound TalkBack observations, QA shutdown and settings restoration remain required;
the fresh AVD is disposable. These methods do not read or operate a user's device.

This isolates an App input contract that the earlier history-cleanup failure
prevented from reaching hide/reopen. It does not relax or replace the original
history-management methods, their audits or failures. No previous partial paste
or complete emoji/editing result is credited to the new methods. The collector
rejects cross-method substitution, missing hide/reopen states, history claims,
non-panel suggestions, repeated/refused actions and missing refreshed identity.

Local validation: panel auditor52, selector/admission8, editing auditor16 and
existing instrumentation parser13 passed.

Fixed source `efc2c3f32e2ae6268f497c8311ad94e4feb9be90`, run47325348440,
built successfully and executed both new cases once. Textarea job145017572436
passed: actual panel paste delivered `面板測試🙂` once; all five DOM states showed
the expected value, final caret6..6, one input and no blur, with unchanged draft
and counters after hide/reopen. The exact-source auditor, four bound TalkBack
phases, owned primary clipboard cleanup, QA shutdown and six-setting restoration
all passed. This establishes the textarea draft contract, not Gboard history
management or physical TalkBack gestures.

Editor job145017571820 failed at `clipboard_enable`: the one refreshed and
AX-focused enable action returned false before synthetic clipboard writes. The
new bounded post-refusal read completed in900ms and saw ordinary keys. It issued
no additional action and did not turn the failure into a pass. All four service
phases and runner cleanup/restoration passed. Overall this source is1pass/1fail;
the failed editor case was not rerun.

The preceding source4d3917b7/run47323817070 edit-menu diagnostic is also complete
as an intentional incomplete result. Its one exact menu click returned true;
the following tree showed152ordinary-key nodes with no owned/checkable/selected
item. DOM text, caret, counters and focus remained unchanged across that probe.
No history selection/deletion was issued or verified. The original history
auditor correctly rejected it. Its full lifecycle and cleanup records are retained.

Play64f06827/run47322804245 attempts1and2 both stopped on Maven Central HTTP429
before native execution; neither adds a textarea runtime result. The next Play
sourceeadea88a/run47327194376 reuses one exact existing default-branch dependency
cache with a restore-only action, builds once, and selects two new clipboard
draft cases plus the still-unexecuted textarea pre-key diagnostic. It does not
repeat completed editor-editing/emoji cases, alter dependencies or compiler pins,
save new caches, or change product source. Runtime results are pending.

Local receipt files: `gboard-draft-efc2c3f3-summary.json`,
`gboard-clipboard-4d3917b7-inspection.json`, and
`play-gboard-64f06827-attempt2-build-failure.json` under
`~/.local/share/woowtech-mika/evidence/poco-share-input-20261203/`.

## Single-action timing diagnostic

The efc2 editor failure and textarea pass have identical pre-enable node records,
including the exact visible/enabled target and refreshed AX focus. Both returned
to ordinary keys after their one click. Only the textarea subsequently verified
enabled clipboard and delivery. These different fresh AVDs do not establish a
field-specific cause or justify another selector, click retry or longer wait.

The next editor-only diagnostic records query completion, refresh completion and
the single action's start/end using both elapsed realtime and uptime. The action
end is captured before the existing post-refusal snapshot, including when the
call throws. Original false results, exceptions, assertions and action counts are
unchanged. This adds observations only and is not a product fix.

[API35 AOSP](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-15.0.0_r1/core/java/android/view/accessibility/AccessibilityInteractionClient.java)
uses a five-second uptime-based callback wait after synchronous dispatch. False
also covers dispatch/connection failures and a negative callback. Fast return can
exclude a full callback wait; a roughly five-second call is only compatible with
timeout, not proof of it. No automatic cause or success classification is added.

Play dependency diagnostic source755b73d0/run47330621368 found the nine unresolved
coordinates absent from the restored cache and then fetched metadata from the
official repositories, with no FAILED dependency entries or HTTP429 in its report.
This establishes metadata resolution only. Its subsequent run47331405209 builds
the same source for the three new Play methods; OS results are still pending.

Source`09d6eba65b1de72d11525c8d29626686dabacda7`, run`47331990476`,
built successfully and executed editor job`145040741777` once. It failed again at
the single `clipboard_enable` click, before clipboard writing. The exact-source
receipt, three timed actions, four bound TalkBack phases, QA stop and six-setting
restoration were checked. Opening the panel returned true in31ms, AX focus true
in3ms, then CLICK false in63ms (both uptime and elapsed realtime). Query-to-click
was10ms and all refresh guards matched. A complete five-second callback wait did
not occur; this does not identify which dispatch/target path returned false.
The original failure and post-action snapshot remain. No retry was performed.
Local diagnostic: `gboard-panel-timing-09d6eba6.json`.

Play755b73d0/run47331405209 subsequently built and executed the three new methods,
with0passed/3failed. Editor failed its enable action; textarea failed its tile
paste action after successful enable/reopen. The Chinese boundary showed focus
already lost before the first key, during the interval after `beforeKeys`; the
cause remains unknown. Every method's TalkBack and cleanup checks passed. See
the independent Play verification record for exact jobs and raw receipt paths.

## Bounded passive Gboard event trace (runtime pending)

The next editor clipboard/draft case keeps the same product, target matching,
refresh guards, single action and failure assertions. It records only event
type, timestamps, content-change flags and the captured Gboard window ID around
opt-in focus/activation. No event text, source traversal, extra click or retry is
added. The isolated fresh single-method process explicitly owns the UiAutomation
listener; Android exposes no previous-listener getter, so ownership remains an
attestation rather than a runtime comparison. Cleanup removes the callback and
poisons the lease if removal fails, retaining the original action failure.

The diagnostic is capped at64 events,16 markers and32KiB. Delayed/coalesced events
and excluded late callbacks do not establish that no transition occurred. Its
auditor preserves the original JUnit outcome even when diagnostic validity is
true. Trace13, selector10 and panel52 Python checks pass; OS execution is pending.
Only editor+clipboard-draft selects the two explicit opt-ins. This does not add a
product fix or claim spoken TalkBack/gesture or physical-device acceptance.

The first trace source3d00f7db/run47354021463 failed during dependency resolution
with Maven Central HTTP429; no Android case ran. Compiler errors were not reported.
The next build reuses the exact existing default-branch Gradle dependency cache
already used by the passing Play658a workflow. It restores only, never saves a
new cache; compiler pins, repository sources and product-source guard remain.
The trace Kotlin/runner/auditor are unchanged. This is infrastructure recovery,
not a functional pass or automatic action retry.
