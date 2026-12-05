# Play foreground website location candidate

This ports the Direct location controller and Android adapter at
`e10731f16473568f118df853a7c1ab05da972a83` onto Play
`f89c16cc553e211f4508fb65937861940a732d57`. The Play Activity retains its existing
pairing/history, external-login and navigation behavior. This is a candidate,
not a published or physical-device-verified feature.

Only the selected HTTPS service may request location. Both the website consent
and Android foreground coarse permission must allow it. The decision is bound
to the WebView, profile, origin and document generation, with a 60-second
deadline. A late permission response cannot authorize another request. No fine
or background permission is added. No consent is persisted in WebView's site
permission store.

Leaving a location-granted WebView destroys it instead of parking it, stopping
its watch. Returning can reload unsaved page state. Before file picking or
sharing, the user can return to save the draft or explicitly reload; the chooser
must not silently destroy the draft. This conservative limitation remains;
approximate position delivery is not a claim of physical GPS accuracy.

`.github/workflows/play-web-location.yml` builds an isolated
`io.woowtech.assistant.dev` debug app with a generated, short-lived HTTPS CA. The
production trust configuration is unchanged. APKs from this workflow are only
synthetic test artifacts. The build checks the merged manifest, fourteen
location controller unit cases, and existing sharing core regressions.

On each of API 35 and 36, eight named instrumentation methods cover site denial,
navigation and Home cancellation, OS denial then allowance, stopping an active
watch, stale OS response rejection, switching profiles, draft preservation at
the sharing warning, and existing media/file-picker regressions. The stale OS
result case uses the actual OS prompt and then a synthetic late callback; it is
not a delayed response from real permission-controller UI. Each method starts
with fresh synthetic app data; there is no reset or retry inside a method. The
runner supplies only synthetic emulator fixes and stores no location coordinates
from the page. Raw method results, exact source, APK hashes and cleanup results
are retained, and every selected method must finish exactly once.

The first run at `ba017937` (`47450164912`) passed all five location methods on
API 35 and four on API 36; the API 36 service-switch instrumentation failed to
attach before any test began. The existing file-picker method failed on both
APIs because its test TLS asset was absent. These failures remain recorded.
The follow-up packages the same temporary certificate at both fixture paths,
verifies the assets in the APK, and requires two process-absent observations
between independent cases. It never retries failed instrumentation. A passing
follow-up alone cannot establish the cause of the earlier attach failure.

The standalone `run.py` can run the same controller unit cases using the
existing pinned Kotlin/JUnit cache. It is not Android runtime validation.
The share and file draft fixtures seed text; they are not keyboard acceptance.
OS hardware, real websites, POCO and Google Play release settings remain separate.

The exact `c0ab804d` artifacts subsequently verified all original seven methods on
both API35 and API36, with fourteen location and eighteen share unit tests. Those
results remain the evidence for the previous source, not for this new change.

The new selector is
`BotWebGeolocationSyntheticDeviceTest#pendingLocationAndPickerCallbacksRejectEachOther`.
Its trigger is explicitly **synthetic native callback ordering**: an actual page
request leaves site consent pending, then the real product file callback must return
null exactly once without launching a picker. In a fresh document, one main-loop
callback launches the real system picker and immediately invokes the real product
location callback before the Activity can pause. It must return false immediately,
without site consent or OS location permission. A synthetic camera PermissionRequest
then reaches the actual product callback in that same main-loop block: it must be
denied exactly once, with zero grants and no media site prompt. No camera is opened.
One actual Back cancels the picker;
the original file callback must return null once and the same WebView, document
timeOrigin/nonce and synthetic draft must remain. No camera, microphone, keyboard
input, file selection, or user-gesture admission is claimed by this ordering test.

Product admission now excludes a pending picker from location/media, and excludes pending
location/media permission from file picking. Existing granted-permission warnings
and sharing checks remain. Teardown attempts picker dismissal, Activity close,
each service removal/readback, server shutdown and monitor removal independently;
errors are aggregated instead of swallowing registry failures. Registry absence
does not assert deletion of a loaded WebView profile. The new eighth method has no
runtime result until a new exact-source CI artifact is collected.

Exact58fc6f8d permission artifacts in run47453947818 have now been collected:
each API35/36 completed8/8 required methods, and location14/share18 unit cases
passed. Original archive SHA256, method logs, source and cleanup were verified.
This supersedes only the new eighth method's pending status above.

Integrated viewport run47455330861 then refused to build because its old
eb864672 product pin correctly detected the location changes. Its three UI cases
were not executed. The follow-up pins both workflow and runner to the independently
reviewed58fc6f8d product and checks the entire app tree (removing the old fixture
exceptions). APK/source/attempt binding and all three functional assertions remain
unchanged. New viewport evidence must be collected independently; earlier Chinese
input and notice passes are not carried forward as current results.
