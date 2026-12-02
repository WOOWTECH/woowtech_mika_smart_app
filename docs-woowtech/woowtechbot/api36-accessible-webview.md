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
