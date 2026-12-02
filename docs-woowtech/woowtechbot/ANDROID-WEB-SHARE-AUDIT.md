# Android service WebView share audit (baseline 6f8db048)

Scope: the woowtech service website hosted by `BotServiceActivity`, including outbound Web Share and inbound Android shares. Findings are source inspection, not a claim about every WebView provider or the current website bundle. No production endpoint or device was used.

| Direction / data | Baseline evidence and gap |
| --- | --- |
| Site → other app, text or URL | No app Web Share implementation found. `BotServiceActivity` has a service-management action sending **service.origin** as `text/plain`/`EXTRA_TEXT`; it does not send arbitrary page content. `BrowserScreen` has a separate URL share. Whether the installed WebView exposes `navigator.share` is provider-dependent and needs the probe below. |
| Site → other app, image or file | No Web Share file bridge or outbound stream handling in the service activity. `FileViewerActivity` shares its own file URI separately; this is not a WebView Web Share implementation. Downloads may save site files to Downloads, which is not the same as sending a Web Share payload. |
| Other app → website, text, URL, image, file, multiple | Main and woowtech manifests declare no SEND/SEND_MULTIPLE activity filter; the service activity is not exported. No flow selects the destination service, transfers text, or consumes incoming stream URIs into a site. URLs may arrive as `EXTRA_TEXT`. |
| Choosing a local file in the page | `onShowFileChooser` uses `ACTION_OPEN_DOCUMENT`, supports multiple and checks service/view/generation on return. This is user-initiated site upload, not Android share reception. Existing synthetic picker tests are in `BotWebFilesSyntheticDeviceTest`. |
| Saving a page-generated file | `BotDownloads` and `DOWNLOADS.md` describe blob/data/HTTP downloads. Their existence does not prove `navigator.share({files})` or receiving from another app. |

A share bridge must not be granted to arbitrary scripts or frames: the WebView may load HTTPS subresources and frames from other origins. The next design needs a browser-authenticated main-frame origin, current document and service ownership, trusted user activation, bounded payload size/count, and reliable cancellation/cleanup across navigation, service switch, pause and destruction. Text/URL can be addressed first. File sharing additionally needs private temporary staging, MIME/name validation, content URI grants, lifecycle/expiry and explicit limits. `canShare` must report only what is actually available. Native Sharesheet launch is not proof of successful delivery, and cancellation/completion behavior must be specified and tested. Do not expose a generic `addJavascriptInterface` as a shortcut.

Inbound sharing is a separate feature: define user destination selection and site-side delivery protocol first; test single/multiple, mixed content, text plus streams, provider errors, URI grants, hostile names/MIME, cancellation and service switches. Do not export `BotServiceActivity` or forward arbitrary extras/URI grants without a designed boundary.

## Isolated instrumentation probe

`BotWebShareCapabilityDeviceTest` uses the real service activity with an in-memory `https://web-entry-fixture.invalid` response, never invokes `navigator.share`, and sends the WebView provider, API level, secure-context status, `typeof` results and four `canShare` results through instrumentation status. A passing probe only means it ran; it does not mean any sharing works. It also asserts that the target package has no Android SEND/SEND_MULTIPLE handlers for representative types. The test requires the `.pocomediaqa` debug package and MULTI_PROFILE. Use only a disposable emulator with a fresh isolated installation; the service registry/profile is mutated and cleaned as far as the app allows.

Example, with Android SDK/JDK 17 set and **only a disposable emulator selected**:

```sh
ANDROID_SERIAL=<disposable-emulator-serial> ./gradlew -PdevInstall -PwoowtechbotTests :app:connectedWoowtechDebugAndroidTest \
  -Pandroid.testInstrumentationRunnerArguments.class=com.wangzan101.mika.woowbot.BotWebShareCapabilityDeviceTest
```

Record raw instrumentation output (including status bundles), APK revision, Android API and WebView provider/version. Repeat across intended provider/API versions. A positive `canShare` is capability detection, not a verified chooser, recipient or byte delivery; a negative result may change with provider version. Future end-to-end tests should use local synthetic recipients and bytes, real trusted pointer input, assert chooser/URI grants and recipient bytes, and cover cancellation, navigation, third-party frames, background/parked views and service switching. Do not direct tests at a real service or user device.

## Verification on this worktree

- `python3 tools/woowtechbot-ui/test-android-share-manifest.py`: 2 tests passed. This inspects source manifests, not the merged APK or runtime resolver.
- `./gradlew --offline --no-daemon -PdevInstall -PwoowtechbotTests :app:compileWoowtechDebugAndroidTestKotlin` with a worktree-local copy of the Gradle cache: failed before compiling the new test because the offline cache lacks `com.google.mlkit:text-recognition:16.0.1` and `com.google.mlkit:text-recognition-chinese:16.0.1`. The core Kotlin compilation did run. No device or emulator test was run; no WebView capability result was obtained.

## GitHub-hosted emulator workflow

`.github/workflows/direct-web-share-probe.yml` is manual-dispatch only. It builds with `-PdevInstall -PwoowtechbotTests` and a per-run debug key, checks the exact app and test package names and the test APK's instrumentation runner/target, and repeats those checks before installation on each API 35/36 emulator. It checks the installed component and target, runs only the two methods in this fixture, validates completion and capability status, and uploads raw instrumentation and installed-component output. The source-manifest guard and receipt-validator tests run before the build.

The workflow has not been dispatched in this worktree. A successful run will report provider-specific `canShare` capability only; it does not invoke sharing, open a chooser, or establish successful delivery. MULTI_PROFILE support is required, and missing support fails the probe.
