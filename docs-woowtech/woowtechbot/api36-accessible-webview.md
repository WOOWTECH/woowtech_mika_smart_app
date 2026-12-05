# API 36 editable ACTION_CLICK candidate

Base: `92e4c080c3040ee52efe638662dc7ab036c0221c`. The original
[run 46921250831](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46921250831)
is unchanged: API 35 / AOSP WebView 124.0.6367.219 passes 4/4; API 36 / AOSP
WebView 133.0.6943.137 fails 4/4, across product and vanilla textarea/contenteditable.
This candidate has not been run on a device or CI. The old vanilla failures are
upstream controls, not acceptance gates for a product-only repair.

## Integration interface

Replace `WebView(this)` with `BotAccessibleWebView(this)` in the owner's
`BotServiceActivity.createWebView`. Keep `WebViewCompat.setProfile` as the first
operation on the instance. The subclass constructor does not call WebView APIs.
This branch deliberately does not edit `BotServiceActivity.kt`.

The repair is restricted to API **36**, package **com.android.webview**, version
**133.0.6943.137**. All other provider versions use the original provider. This
does not assert that every Android 16 device or every Chromium 133 build fails.
Do not widen the gate without a matching reproduction and regression run.

On a foreground host, an incoming `ACTION_CLICK` for a visible, enabled,
focusable, clickable editable virtual node with the advertised actions is
implemented by one provider `ACTION_FOCUS`. There is no preceding/following
native click, injected touch, JavaScript focus, delayed retry, or text mutation.
An already focused editable is left focused (important for an in-flight IME
composition). Other nodes and all other actions delegate unchanged. Provider
failure remains failure. Acceptance of an action still needs a DOM assertion.

This is a product implementation of editable activation, **not** a test-side
replacement of `ACTION_CLICK`. It does not fix upstream vanilla WebView.

## Primary-source findings

Pinned sources were downloaded to the external disk at
`woow-android-build/evidence/api36-focus-source-1203/`.

* Android 16 routes virtual-node actions through `target.getAccessibilityNodeProvider().performAction`:
  [AccessibilityInteractionController, lines 838–870](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/core/java/android/view/AccessibilityInteractionController.java#838).
  [WebView, line 2800](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/core/java/android/webkit/WebView.java#2800)
  returns the Chromium provider. Overriding only the host View's
  `performAccessibilityAction` would miss these virtual nodes.
* [Chromium 133 Java, lines 1181–1190](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/content/public/android/java/src/org/chromium/content/browser/accessibility/WebContentsAccessibilityImpl.java#1181)
  returns true after dispatching click; it does not wait for DOM focus.
  [Native Click and Focus, lines 1278–1305](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/content/browser/accessibility/web_contents_accessibility_android.cc#1278)
  use different manager actions (`DoDefaultAction` and `SetFocus`).
* [Chromium 133 manager, line 940](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/ui/accessibility/platform/browser_accessibility_manager.cc#940)
  silently returns when `HasDefaultAction()` is false.
  [Chromium 124 manager, line 879](https://chromium.googlesource.com/chromium/src/+/refs/tags/124.0.6367.219/content/browser/accessibility/browser_accessibility_manager.cc#879)
  only has a DCHECK for this condition, not that release-path early return.
* [Blink serialization, line 1465 and line 2091](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/third_party/blink/renderer/modules/accessibility/ax_object.cc#1465)
  excludes default-action verbs outside screen-reader mode.
  [Android IsClickable, line 177](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/content/browser/accessibility/browser_accessibility_android.cc#177)
  can still advertise controls as clickable based on their role.
  [SetBrowserAXMode, line 2135](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/content/browser/accessibility/web_contents_accessibility_android.cc#2135)
  selects complete/form-controls/basic modes from service heuristics.
* [Blink OnNativeClickAction, line 7349](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/third_party/blink/renderer/modules/accessibility/ax_object.cc#7349)
  explicitly calls `OnNativeFocusAction` for text fields, without DOM click.
  [OnNativeFocusAction, line 6273](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/third_party/blink/renderer/modules/accessibility/ax_node_object.cc#6273)
  clears existing Android focus before refocusing; doing this on repeat activation
  can interrupt composition, so the candidate avoids it when already focused.

**Inference, not yet a traced root cause:** basic/form-controls AX mode plus the
new default-action guard explains accepted clicks with no renderer events.
The old logs do not expose Chromium's actual AX mode or native action trace.
API level and provider version vary together in the historical matrix. A real
screen-reader-enabled control is still needed; these UiAutomation failures must
not be generalized to TalkBack. The same mechanism could affect noneditable
controls; the editable repair deliberately does not synthesize their clicks.

## Acceptance and limits

Run the unchanged nine original IME/focus cases after integrating the subclass.
Keep the four vanilla/product control results separate; vanilla API 36 need not
pass. Add contract tests for forwarding and product regressions for repeated
editable activation during composition, exact committed Chinese text, one submit,
button activation, independent ACTION_FOCUS, and touch. A button failure must
remain a failure; it is not an editable-focus pass and must not broaden this patch.

Initial validation: standalone Kotlin 2.1.20 compilation against Android SDK 36
(no Gradle build, emulator, phone, push, dispatch, or provider modification).
Device efficacy, keyboard reopening on an already focused field, actual TalkBack,
and other providers remain unverified. No runtime success is claimed.

## Independent serviceInfo experiment and regression selectors

`api36-accessible-webview-selectors.json` lists five independently reportable groups
(27 methods total). Run each class in a **separate instrumentation invocation**, on
both APIs, and retain all outputs even if an earlier group fails. Do not merge
the upstream vanilla controls into the product repair's pass count. No workflow
or runner change is included; the original runners still see their original 9
and 4 test IDs. The owner's combined CI should consume the new JSON groups.

* `original_ime_focus`: the original nine IDs and focus/composition assertions.
  The existing message-send test additionally checks one submission and one DOM
  button click. Counters are synthetic fixture data, not live messages.
* `product_regression`: four new tests require an actual `BotAccessibleWebView`
  in the product host. Both editor types receive ACTION_CLICK, begin composition,
  receive a second ACTION_CLICK, and must retain focus/composing text without
  focusout or premature compositionend, then commit exactly one `你好` with no
  submission. Independent button tests require one real DOM click/counter change
  for ACTION_CLICK and injected touch respectively. The button starts enabled,
  so its result does not depend on editable focus having succeeded first.
* `provider_contract`: eight tests exercise the exact version gate; one internal
  focus call and no replay; focused-node no-op; failure propagation; noneditable
  button forwarding; disabled/hidden/missing-node and background/host guards;
  independent focus, selection, text and accessibility-focus actions; and every
  public provider query/extra-data method. These are contract tests, not proof
  of renderer focus or composition.
* `default_host_control`: the four historical controls remain strict; vanilla
  failure on API 36 remains a failure. The shared HTML asset is unchanged.
* `screen_reader_like_control`: two **additional** vanilla tests use the same
  asset, set serviceInfo before launching it, and keep ACTION_CLICK + DOM target
  focus + focusin assertions. They request `TYPES_ALL_MASK`, `FEEDBACK_SPOKEN`,
  `FLAG_INCLUDE_NOT_IMPORTANT_VIEWS`, and `FLAG_RETRIEVE_INTERACTIVE_WINDOWS`.
  Configuration readback is asserted. The prior serviceInfo is copied with Parcel
  and restored in finally, including after failure. There is no test-side focus,
  click handler mutation, or assumption that requesting spoken feedback runs a
  speech engine or makes UiAutomation TalkBack.

The two repeated-composition tests are deliberately strict on **both** APIs.
Chromium's existing Android refocus path can also blur an already focused field
on API 35. Since the repair is version-gated, a new API 35 failure here would be a
newly exposed baseline limitation, not evidence that the API 36 gate ran. Retain
it and its event trace; do not silently skip it or count it as a pass.

Relevant official configuration sources:

* [UiAutomation.setServiceInfo](https://developer.android.com/reference/android/app/UiAutomation#setServiceInfo(android.accessibilityservice.AccessibilityServiceInfo))
  permits changing the automation service's event/feedback/flag configuration.
  [AccessibilityServiceInfo](https://developer.android.com/reference/android/accessibilityservice/AccessibilityServiceInfo)
  documents spoken feedback, node inclusion and window retrieval. Touch exploration
  is a different capability and changes input semantics; this experiment does not
  enable it or set the obsolete enhanced-web-accessibility flag.
* [Chromium AccessibilityState, lines 189, 499, 547 and 701](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/ui/accessibility/android/java/src/org/chromium/ui/accessibility/AccessibilityState.java#189)
  derives screen-reader mode from selected/scrolled/announcement events in the
  **enabled services visible to the App**, not spoken feedback alone. The new
  observations include both UiAutomation serviceInfo and that separate list.
* [Android 16 AccessibilityManagerService, lines 1493–1533](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/services/accessibility/java/com/android/server/accessibility/AccessibilityManagerService.java#1493)
  returns an empty enabled-service list while automation suppresses services.
  [UiAutomationManager, line 171](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/services/accessibility/java/com/android/server/accessibility/UiAutomationManager.java#171)
  shows that this is the default unless the connection uses
  `FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES`. Even without suppression, the list
  is built from bound real services, not the separate automation service.

Consequently, **changing UiAutomation serviceInfo alone may not change Chromium's
AX mode**. A failed screen-reader-like case with an empty App-visible service list
does not disprove the AX-mode explanation. A passing case would show that this
configuration is sufficient in that environment, and calls the need for the
product workaround into question. Confirming real-service mode would require an
additional explicitly enabled synthetic accessibility service with non-suppressing
UiAutomation, or actual TalkBack; neither is silently substituted in this patch.
No claim of an upstream defect affecting TalkBack or a necessary production fix
is made without that evidence.

Local verification for the additional tests: compile the six changed/new Kotlin
sources (product class plus five test classes) against SDK 36, cached AndroidX/JUnit
dependencies and the previously compiled product classes. This checks Kotlin/SDK
signatures only; it is not a fresh whole-app build, DEX/manifest verification or a
device test. Compilation logs and command are under
`woow-android-build/evidence/api36-focus-source-1203/compile/` on the external disk.


## OS-bound reader-like service: next CI handoff

Run 46996224435, exact built head `d4a04e09bb58728887e543361512e3e44df0a34f`:
API 35 passed 23/23. API 36 passed 19/23: original suite 8/9 (send button not
exposed enabled), product regression 3/4 (noneditable ACTION_CLICK count 0),
provider contract 8/8, UiAutomation-only reader-like vanilla 0/2. The last two
are separate diagnostics, not product failures. All four failures remain recorded;
editable focus success does not repair or excuse either button failure.
Owner receipts: `/Volumes/RustDeskBuild/woow-android-build/evidence/share-focus-1203/d4a04e09/`.
Own sanitized evidence: `/Volumes/RustDeskBuild/woow-android-build/evidence/focus-repair-run-46996224435/`.

This commit changes **tests only**. It does not expand, remove, or assert the need
for the product shim. The next experiment deliberately supports the original
platform WebView constructor. If plain WebView passes with the real service,
reassess the shim as a test-environment workaround, not a required product fix.
The actual Chromium AX mode is still an inference; neither the service's name
nor FEEDBACK_SPOKEN alone proves it, and this service is not TalkBack.

Use `next_ci_group_ids` in `api36-accessible-webview-selectors.json`, in order,
on API 35 and 36, with **one instrumentation invocation per class**. Pass each
group's `instrumentation_args` as `-e key value`; the runner must not silently
ignore those fields. The two groups are:

* `real_service_product`: `BotWebRealServiceProductDeviceTest`, 15 methods.
  Required arguments: `-e enableReaderLikeService true -e expectedProductWebView platform`.
  These directly call the original 9 strict tests, existing 4 regression helpers,
  and 2 new keyboard helpers. The class asserts the exact product WebView class;
  `platform` requires `android.webkit.WebView`. A separately labelled candidate
  experiment can pass `-e expectedProductWebView candidate` instead. No constructor
  or production permission changes are included here.
* `real_service_vanilla`: `BotWebRealServiceVanillaDeviceTest`, 6 methods.
  Required argument: `-e enableReaderLikeService true`. Covers independent
  textarea/editor ACTION_CLICK, Chinese composition in both, a noneditable button,
  and Chinese send with enabled-state and exact-one-click/submission assertions.

The product/vanilla HTML bytes match (SHA-256
`af5256332d4ee294cdaf901020329abc3be3b14db9e180192902ff714af5c9c1`).
The plain Java vanilla Activity runs in the test APK process. Its nonce-scoped
broadcast bridge only invokes native InputConnection composition/commit/finish
operations, after ACTION_CLICK has independently focused the field. JavaScript
only reads DOM observations. A native diagnostic label includes actual provider,
DOM events/counters, and the service list seen **inside that vanilla process**.
There is no test-side focus fallback, synthetic DOM click, or text assignment.

The Java service and XML metadata live only in androidTest. A BIND_ACCESSIBILITY_SERVICE
protected service declares all events, spoken feedback, include-not-important and
retrieve-windows flags, and content retrieval capability. It performs no actions,
logs no accessibility content, and claims no speech/TalkBack implementation.
ReaderLikeServiceFixture requires explicit opt-in and ranchu/goldfish hardware,
saves both secure accessibility settings, appends only the test component through
UiAutomation shell, and restores the original values (including absent keys) in
finally. It checks the OS-bound component, reader event mask, feedback, and retrieval
capability via the app's AccessibilityManager before WebView creation and again
after each test; vanilla also checks its own process list. An absent service is a
fixture failure, never an ACTION_CLICK pass or a skipped assertion.

Every helper on the real-service path calls `getUiAutomation(FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)`.
The shared original fixture accepts that explicit flag; its historical default
remains zero. Per the official
[Instrumentation contract](https://developer.android.com/reference/android/app/Instrumentation#getUiAutomation(int)),
the zero-argument getter is equivalent to zero flags and changes the existing
instance's flags. The
[UiAutomation flag](https://developer.android.com/reference/android/app/UiAutomation#FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
allows real services to stay/start running. Do not interleave historical classes
in the real-service invocation. No workflow, runner, device setting outside the
opted-in fixture, or main manifest has been changed.

The two new IME tests require initial ACTION_CLICK to show the IME, dismiss it
using InputMethodManager without blurring, begin composition while hidden, then
send the same field another ACTION_CLICK. They assert actual WindowInsets IME
visibility, unchanged focus/composition boundaries and composing text, successful
Chinese commit, and no submission. They never call showSoftInput or ACTION_FOCUS
to make the click pass. Additional `default_ime_reopen` selectors preserve an
independent default-automation candidate experiment; those are not selected for
the next plain-WebView acceptance run. The original 9/4/8/4/2 IDs remain intact.

Local verification: SDK 36 javac for the two new Java components and Kotlin 2.1.20
compilation of ten product/test sources against cached dependencies/product classes;
selector/method equality, identical HTML bytes, manifest/XML checks and diff check.
Logs: `evidence/api36-focus-source-1203/compile/real-service/` on the external disk.
This is not a full Gradle APK/manifest-merge/DEX build or runtime proof. No local
emulator, phone, push, dispatch, or CI rerun was used. Forced process termination
cannot run finally; only use these opt-in classes on disposable CI emulators.


## Run 46999421092: service setup transport failure

Built head `1175f17e24e098fba76d629f48d82357c569d519` compiled successfully. On
**each** API, all product 15 and vanilla 6 cases failed in setup at the first
`enabled_accessibility_services` write: expected the test component, read back
null. There are zero focus, IME-reopen, button-activation or vanilla DOM observation
records. Thus these are 42 retained setup failures, not evidence about platform
WebView ACTION_CLICK, the reader-mode hypothesis, or IME-window behavior.
The per-method receipts, redacted logs and observation summaries are preserved at
`/Volumes/RustDeskBuild/woow-android-build/evidence/real-service-run-46999421092/`.
Sharing results remain the sharing owner's scope.

The shell transport is wrong in the initial fixture. Android 16
[UiAutomationConnection.java, line 551](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/core/java/android/app/UiAutomationConnection.java#551)
passes the string directly to `Runtime.getRuntime().exec(command)`, without a
shell parser. Consequently shell-style single quotes around our settings key and
component are literal argument bytes, so the unquoted Settings.Secure lookup reads
a different key. The downloaded pinned primary source is in the evidence folder.
An isolated JVM reproduction confirms literal quotes in the old argv.

The repair starts only `/system/bin/sh` using
[executeShellCommandRw](https://developer.android.com/reference/android/app/UiAutomation#executeShellCommandRw(java.lang.String))
and sends the complete quoted script through its stdin descriptor. It captures
stderr in stdout, requires an explicit zero exit marker, closes both descriptors,
and polls exact Settings.Secure readback for up to five seconds. This preserves
empty values as empty arguments and restores absent values with delete. App-visible
OS-bound service and all functional assertions remain strict. The previous
`c3cddd71` cleanup commit independently attempts every restore/verification step
and aggregates errors after serviceInfo restoration; keep that change too.

Read-only service diagnostics now include API/hardware, Configuration keyboard,
keyboardHidden/hardKeyboardHidden, default IME and show_ime_with_hard_keyboard.
No keyboard setting was changed: the failed run never reached an IME test.
Selectors and required runner arguments are unchanged. No main source, production
permission, constructor, workflow, sharing fixture, push, dispatch or emulator was
changed or executed by this repair.

Validation: SDK Kotlin compilation; a host JVM/real-shell transport probe checks
old literal-quote reproduction, new component/empty/apostrophe/space argument
round trips, absent-key delete argv, and stderr/nonzero status capture. Probe source
and output are in `real-service-run-46999421092/shell-transport/`. These tests do not
claim Android settings/service binding or WebView runtime success; that still
requires the owner's next CI run.


## Run 47001925187: real-service platform baseline and repeat-only candidate

Exact built head `6289ad0455af93faf4aa20feb46517f9151b61e5`, platform product
constructor `WebView(this)`. API 35: product **12/15**, vanilla **5/6**. API 36:
product **11/15**, vanilla **6/6**. Every one of the 42 focus methods sees the real
test service at its required phases, records restored settings/service visibility,
and has no reported cleanup error. Sharing is a separate owner's scope.
The sanitized per-method receipts, full observations, source manifests and restoration
audits are retained at
`/Volumes/RustDeskBuild/woow-android-build/evidence/real-service-run-47001925187/`.
These are actual failures, not expected-pass overrides.

| Suite | Method | API 35 | API 36 |
| --- | --- | --- | --- |
| product | `accessibleControlsExposeStateAndCanSubmitChineseText` | passed | passed |
| product | `chineseCompositionAndReplacementReachTextarea` | passed | passed |
| product | `chineseCompositionReachesContentEditable` | passed | passed |
| product | `contrastEditorActionClick` | passed | passed |
| product | `contrastEditorActionFocus` | passed | passed |
| product | `contrastEditorTouch` | passed | passed |
| product | `contrastTextareaActionClick` | failed | passed |
| product | `contrastTextareaActionFocus` | passed | passed |
| product | `contrastTextareaTouch` | passed | passed |
| product | `focusedEditorActionClickReopensIme` | failed | failed |
| product | `focusedTextareaActionClickReopensIme` | failed | failed |
| product | `nonEditableButtonActionClickActivatesExactlyOnce` | passed | passed |
| product | `nonEditableButtonTouchActivatesExactlyOnce` | passed | passed |
| product | `repeatedEditorActionClickPreservesComposition` | passed | failed |
| product | `repeatedTextareaActionClickPreservesComposition` | passed | failed |
| vanilla | `vanillaChineseSubmitActionClickExactlyOnce` | passed | passed |
| vanilla | `vanillaEditorActionClick` | passed | passed |
| vanilla | `vanillaEditorChineseComposition` | passed | passed |
| vanilla | `vanillaNonEditableButtonActionClick` | passed | passed |
| vanilla | `vanillaTextareaActionClick` | failed | passed |
| vanilla | `vanillaTextareaChineseComposition` | passed | passed |

API 35 failure classification matters:

- `contrastTextareaActionClick`, `focusedEditorActionClickReopensIme`, and
  `vanillaTextareaActionClick` fail waiting for a visible editable node **before
  the first ACTION_CLICK**. Vanilla's DOM is loaded, active element BODY,
  `hasFocus=false`, native window focused/view unfocused, real service visible.
  Existing receipts do not contain enough tree detail to distinguish missing,
  invisible, stale-cached or differently exposed nodes. These are unresolved
  readiness failures, not evidence that an accepted click failed to focus.
- `focusedTextareaActionClickReopensIme` executes both clicks: initial actual IME
  visible, hidden without blur, repeated click accepted but actual IME stays
  hidden. DOM/input focus and composition are preserved. This is a real repeat
  activation/IME failure, distinct from the API 36 behavior.

API 36's repeated textarea/editor composition tests and both IME reopen tests
fail on an extra focusout/focusin pair. Both IME reopen tests show **actual IME
visible again**. The editor reopen observation also contains compositionend;
not every captured failure snapshot contains compositionend, so blur/refocus is
the common observed fact. No keyboard setting is changed: hardware configuration
cannot explain these API 36 failures, and API 35's initial IME was already visible.

The first-click no-op and noneditable button failures from the older default
UiAutomation run are not reproduced on API 36 with the OS-visible service. This
supports removing the old first-click shim for this fixture/provider combination;
it does not prove all Android providers or actual screen readers behave identically.

### Primary source and semantic boundary

Pinned Chromium
[124 AXObject::OnNativeClickAction](https://chromium.googlesource.com/chromium/src/+/refs/tags/124.0.6367.219/third_party/blink/renderer/modules/accessibility/ax_object.cc#7016)
and
[133 AXObject::OnNativeClickAction](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/third_party/blink/renderer/modules/accessibility/ax_object.cc#7349)
route text-field activation to the native focus action. In
[124 AXNodeObject::OnNativeFocusAction](https://chromium.googlesource.com/chromium/src/+/refs/tags/124.0.6367.219/third_party/blink/renderer/modules/accessibility/ax_node_object.cc)
that action calls Focus directly. In
[133's Android branch](https://chromium.googlesource.com/chromium/src/+/refs/tags/133.0.6943.137/third_party/blink/renderer/modules/accessibility/ax_node_object.cc#6314),
it first clears an already-focused element, then focuses it. The source difference
matches the CI focus traces; attribution of the remaining API 35 tree readiness
failures is still open. Downloaded pinned sources are kept under external evidence
`api36-focus-source-1203/`.

A repeated provider ACTION_CLICK or ACTION_FOCUS cannot avoid that 133 branch.
The reviewed public provider API exposes no verified alternate action that both
preserves this activation path's DOM events and prevents its blur. A host-level
click does not target the virtual editable; fabricated JavaScript clicks and touch
substitution are excluded. This is not a claim that no upstream Chromium fix could
exist. The standalone plain WebView repeated controls below provide the next
host-independent experiment.

### Candidate interface and tradeoff

New product class (separate from historical `BotAccessibleWebView`):
`com.wangzan101.mika.woowbot.BotInputPreservingWebView`.
The owner integrates `BotInputPreservingWebView(this)` at the existing constructor,
then sets `-e enableReaderLikeService true -e expectedProductWebView preserving`.
No constructor, profile setup, manifest, sharing test, runner or workflow is changed
in this patch. No WebView calls occur in the subclass constructor, preserving the
host's ability to choose its isolated profile first.

Only the reproduced combinations are enabled: API 35 / `com.android.webview`
`124.0.6367.219`, API 36 / `com.android.webview` `133.0.6943.137`. Other combinations
return the original provider. Within that gate, only an attached, shown, window-
and view-focused host's visible/enabled/clickable/focusable editable virtual node
with **input focus** and ACTION_CLICK capability is intercepted on ACTION_CLICK.
First activation, noneditable nodes and all other actions/queries are delegated
unchanged, with original arguments and return values.

If the IME is visible, the repeated activation is already satisfied. Otherwise,
[InputMethodManager.showSoftInput(view, 0)](https://developer.android.com/reference/android/view/inputmethod/InputMethodManager#showSoftInput(android.view.View,%20int))
makes an explicit native IME request. The subclass does not call requestFocus,
ACTION_FOCUS, restartInput or JavaScript, and does not replace the InputConnection. Its boolean is only
request acceptance, **not proof of visibility**. False remains false with no
provider click/focus fallback. Existing tests still require the real WindowInsets
IME window to become visible, unchanged composition/focus boundaries, exact Chinese
commit and no submission; accepting a native request alone never passes those tests.

**Semantic tradeoff:** the intercepted repeat does not invoke the underlying
provider default action or forward/synthesize its DOM click. IME display may still
affect window/layout events. The intercepted repeat therefore does not promise
to preserve arbitrary HTML editable click handlers, user-activation notifications,
autofill triggers, or other provider activation side effects. The patch preserves
input/composition for this narrow state; it is not a general HTML activation shim.
First-click and noneditable delegation are explicitly tested. No safe event-
preserving alternative has been demonstrated for these provider builds.

### Fixed selectors and remaining verification

`api36-accessible-webview-selectors.json` schema 3 contains exact method lists and
arguments. `real_service_product` retains all 15 strict methods; its candidate
argument is now `preserving`. The raw product host remains runnable with the exact
platform constructor and `expectedProductWebView=platform` (also recorded in
`raw_platform_product_args`). The historical `candidate` value still denotes only
the obsolete first-click experiment.

- `repeat_click_provider_contract`: 9 new contracts cover the two exact gates,
  first/noneditable clicks and false propagation, visible/hidden IME handling,
  rejected native requests without replay, host/node eligibility, unrelated actions,
  and all provider queries/extra data. These are not runtime DOM proof.
- `real_service_vanilla`: original 6 plain framework WebView controls, unchanged
  functional assertions and fixture HTML bytes.
- `real_service_vanilla_repeat`: 4 new independent controls for repeated composition
  and IME reopen on textarea/contenteditable, using the same native InputConnection
  bridge and real WindowInsets. These stay plain WebView regardless of product
  constructor and retain strict failures; a product patch cannot repair them.

Product acceptance and raw-platform diagnostics are separately enumerated in the
JSON. Run each class in its own instrumentation invocation. Preserve raw failures
as diagnostic evidence, rather than declaring them passing or replacing AX_CLICK.
All existing nine original assertions and 50 historical selector methods remain.

For API 35's readiness failures, extra diagnostics record native/DOM state plus
AX tree labels, classes, visibility, input focus, actions and bounds. After a timeout
is already fixed as failure, a cache-clear comparison queries a fresh tree; it
cannot turn that case into a pass and performs no activation/retry. This distinguishes
possible cache issues in a later run without silently changing readiness behavior.

Small verification: SDK 36 javac (two Java test components) and Kotlin 2.1.20 compile
(14 product/test sources) passed against cached SDK/dependencies; only the existing
TYPE_ANNOUNCEMENT deprecation warning. Final selector equality, unchanged original
assertions/HTML bytes, forbidden activation checks and git diff checks are recorded
under external `api36-focus-source-1203/compile/repeat-click/`. This is not a full
Gradle APK/manifest/DEX build or device proof. The candidate's actual native IME and
composition behavior still needs the owner's CI; API 35 missing-node attribution,
other providers/versions, real TalkBack and real Chinese keyboard UI remain unverified.
No local emulator/phone, push, dispatch, CI rerun, or large local build was used.
