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
