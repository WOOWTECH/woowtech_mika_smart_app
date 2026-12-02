# Play editions: woowtechbot services, push and pairing (2026-11-29, play.8 / play.4)

The owner decided on 2026-11-29 (19:4x) that the Play editions get the full woowtechbot features of the direct-download edition. The editions are io.woowtech.assistant (flavor `woowtech`) and com.apporo.assistant.play (flavor `apporoplay`). This branch brings main's code (95553c49, release commit ea52da87) onto the Play trunk a4f92d94. io.woowtech.assistant becomes **play.8** (versionCode 8) and com.apporo.assistant.play **play.4** (versionCode 4, from play.3).

## What was ported

| Item | Direct edition (main) | Play editions |
| --- | --- | --- |
| Services list and switcher: ⇄ in the inbox's top row, `BotServicesActivity` | yes | Same code, both flavors |
| Service web pages: `BotServiceActivity`, one WebView profile per service, the injected `workspace-controls.js`, `workspace-list.js` and `workspace-downloads.js`, page transitions | yes | Same code |
| "Add woowtechbot service" in the ＋ menu and the services sheet | yes | Same code; **HTTPS only** (see below) |
| Pairing: the server's QR (`openmausbot://pair?address=…&code=…`) via Google's code scanner | yes | Same code; the scanner class is in `src/playbot` |
| Bot notifications: 🔔, `BotPushSettingsActivity`, FCM push, previews read from the service | yes | Same code; each flavor's own Firebase client |
| Downloads from service pages, resume of the last bot page from the launcher, a notification's tap | yes | Same code |
| Onboarding skips welcome and model setup while a service is saved | yes | Same code |
| Bot panel ⇄ / 🔔 | none on main (the panel has ⚙ and ✕) | nothing to port |

Files:
- `app/src/main/java/com/wangzan101/mika/woowbot/**`, `core/src/main/kotlin/com/wangzan101/mika/core/woowbot/**`, `app/src/main/assets/woowtechbot/**` and the strings `bot_services.xml`, `bot_push.xml`, `bot_workspace.xml` (English and Traditional Chinese) are main's.
- The four tablet strings in `bot_tablet.xml` (sw600dp) and `Theme.Mika.Sheet` in `themes.xml` are main's too.
- Unit tests, as on main: `BotDownloadNamesTest`, `BotOriginTest`, `BotPairingQrTest`, `BotServiceRegistryTest`, `BotWorkspaceAppearanceTest` (app) and `BotPushHttpTest`, `BotPushInboxTest`, `BotPushPreviewTest`, `BotPushTest` (core). Also `OnboardingTest` (+1 case) and `ChannelNamesTest` (bot notification channels).
- Main's flavor-only Firebase and QR classes (`BotFirebaseMessagingService`, `BotFirebaseTokens`, `DirectBotQrScanner`) are in the new `app/src/playbot/java`, which both Play flavors add as a source directory. Shared code loads them by name, as on main.
- `tools/woowtechbot-ui` (the injected scripts' node tests) and `tools/woowtechbot/firebase_config.py` (now for the two Play packages, with its test).

## The switch

`BuildConfig.WOOWTECHBOT_ENABLED` is on in both Play flavors and off in `upstream` and `apporo`. It gates:
- the push runtime (`MikaApp`) and the notification-tap and resume entries (`MainActivity`);
- the three activities;
- ⇄, 🔔 and "add woowtechbot service" in the inbox (`BotUiHistory`);
- the onboarding skip.

Turned off in a Play flavor, the inbox is ⚙ and ＋ only, as in play.7. The Play look (colours, dialogs, the full-page inbox) stays on `PLAY_EDITION`.

## Play-specific differences from main

- **HTTPS only.** A Play edition has no "trusted LAN HTTP" option. The add-service dialog hides it and says "an HTTPS origin". `BotServiceRegistry.add` refuses `http` there. This matches `PlayTransportPolicy` and the flavors' network security config, which blocks cleartext except to localhost (`WoowtechManifestTest.playFlavorsAllowCleartextOnlyOnThePhone`).
- **androidx.fragment 1.3.6.** The Play flavors depend on it directly. Play services bring fragment 1.1.0, which makes the release lint fail (`InvalidFragmentVersionForActivityResult`). The direct edition gets 1.3.6 through ML Kit's appcompat, which the Play editions do not include.
- **Firebase package check.** `BotFirebaseTokens` accepts the flavor's own package (`BuildConfig.WOOWTECHBOT_FIREBASE_PACKAGE`), not `io.woowtech.agent`.

## Left out

- The woowtechbot device tests (`app/src/androidTest/.../woowbot/`), `woowtech/tools/woowtechbot-device-test.py` and `.github/workflows/woowtechbot-device.yml`. They passed on the direct edition with the same code; bringing them here needs a Play test-APK build and emulator jobs.
- `tools/woowtechbot-push-adapter` (the relay's server shim), `tools/woowtechbot/wif` (relay provisioning) and `tools/woowtechbot/check_apk.py`. These are server-side or release-machine tools, not part of the app.
- Everything on main that is not woowtechbot and that Play rejects or this line removed: phone control (accessibility, shell helper), self-update (`REQUEST_INSTALL_PACKAGES`), `USE_EXACT_ALARM`, `WRITE_SECURE_SETTINGS`, `INTERACT_ACROSS_USERS_FULL` and `READ_MEDIA_*`.

## Permission and manifest diff against play.7

The following section records the historical 2026-11-29 release. The later geolocation integration candidate adds
`ACCESS_COARSE_LOCATION` to both Play flavor manifests; see `PLAY_WEB_GEOLOCATION_CANDIDATE.md` for its current scope
and validation. These historical release claims do not validate the candidate.

These are the merged manifests of the release APKs that CI built from this branch (the woowtech job's "Permissions and components (APK)" step), compared with play.7's (PR #81, artifact `woowtech-apk-307ff442…`). com.apporo.assistant.play play.4 has exactly the same additions; only its browser entry's class differs (`.apporo.BrowserOpenActivity`).

**Flavor manifests (source).** `src/woowtech` and `src/apporoplay` add no `uses-permission`. They add:
- the five woowtechbot components below;
- Firebase's init provider removed (`tools:node="remove"`);
- `firebase_messaging_auto_init_enabled=false` and `firebase_analytics_collection_enabled=false`.

**Permissions (merged APK).**
- Added: `com.google.android.c2dm.permission.RECEIVE`. This comes from firebase-messaging; it is the normal (install-time) permission that receiving FCM messages needs.
- Unchanged: `INTERNET`, `RECORD_AUDIO`, `ACCESS_NETWORK_STATE`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, `POST_NOTIFICATIONS`, `WAKE_LOCK`, `SCHEDULE_EXACT_ALARM`, `RECEIVE_BOOT_COMPLETED`, and the package's `DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`.
- Still absent: `BIND_ACCESSIBILITY_SERVICE`, `REQUEST_INSTALL_PACKAGES`, `WRITE_SECURE_SETTINGS`, `INTERACT_ACROSS_USERS_FULL`, `READ_EXTERNAL_STORAGE`, `READ_MEDIA_*`, `USE_EXACT_ALARM`, `CAMERA` (the code scanner runs in Google Play services).

**Components added (merged APK).**

| Component | From | Exported |
| --- | --- | --- |
| `.woowbot.BotServicesActivity`, `.woowbot.BotServiceActivity`, `.woowbot.push.BotPushSettingsActivity` | this app | no |
| `.woowbot.push.BotPushRefreshJob` (JobService, `BIND_JOB_SERVICE`) | this app | no |
| `.woowbot.push.BotFirebaseMessagingService` (`MESSAGING_EVENT`) | this app | no |
| `com.google.firebase.iid.FirebaseInstanceIdReceiver` | firebase-messaging | yes, only to holders of `com.google.android.c2dm.permission.SEND` (Google Play services) |
| `com.google.firebase.messaging.FirebaseMessagingService`, `com.google.firebase.components.ComponentDiscoveryService` | Firebase | no |
| `com.google.android.datatransport…TransportBackendDiscovery`, `…JobInfoSchedulerService`, `…AlarmManagerSchedulerBroadcastReceiver` | Firebase's transport | no |
| `com.google.mlkit.vision.codescanner.internal.GmsBarcodeScanningDelegateActivity` | code scanner | no |
| `com.google.mlkit.common.internal.MlKitComponentDiscoveryService`, `com.google.mlkit.common.internal.MlKitInitProvider` | ML Kit common (code scanner) | no |
| `com.google.android.gms.common.api.GoogleApiActivity` | Play services | no |

Nothing else was removed or changed. `com.google.firebase.provider.FirebaseInitProvider` is not in the APK.

## Firebase and secrets

- **Build input.** The build reads each Play flavor's Firebase client from a properties file named by an environment variable. The file holds `applicationId`, `google_app_id`, `google_api_key`, `gcm_defaultSenderId` and `project_id`:
  - `WOOWTECHBOT_FIREBASE_PROPERTIES`: io.woowtech.assistant;
  - `APPORO_PLAY_FIREBASE_PROPERTIES`: com.apporo.assistant.play.

  `applicationId` must equal the flavor's package. The direct edition's io.woowtech.agent client and other products are refused. Without the file the build has push off: the bot-notification page says this build has no Firebase configuration.
- **Producing the file.** `python3 tools/woowtechbot/firebase_config.py --package <package> google-services.json <file outside the repo>`.
- **CI secrets (not set; set them in the repository, then run the workflow manually):**
  - `WOOWTECHBOT_PLAY_FIREBASE_CLIENT_PROPERTIES`
  - `APPORO_PLAY_FIREBASE_CLIENT_PROPERTIES`

  Each holds the contents of that file. The woowtech workflow passes them only outside pull requests. Outside pull requests a missing one fails the build, as main does for the direct edition.
  - These are new secret names. The direct edition's `WOOWTECHBOT_FIREBASE_CLIENT_PROPERTIES` holds the io.woowtech.agent client, which the Play build refuses.
  - A bundle built by a pull request has push off. The play.8 / play.4 bundles for Google Play must come from a non-PR run with the secrets set.
- **Firebase side (owner):** register io.woowtech.assistant and com.apporo.assistant.play as Android apps in the Firebase project that sends woowtechbot pushes (or projects of their own), and download each app's `google-services.json`.
  - The woowtechbot server's push relay must be allowed to send to those apps: same project, or credentials for theirs.
  - Nothing was created or changed in Firebase or the Play Console.

## Data safety and privacy policy notes

What the woowtechbot features send, and where:

- **To the woowtechbot services the user adds or pairs (user-chosen servers, HTTPS):**
  - everything on the service's own website: messages, uploaded files, sign-in;
  - the WebView profile's cookies for that site, which are kept on the device in a profile of its own;
  - for bot notifications, after the user turns them on: the device's FCM registration token and the service ID, sent to `<service>/api/woowtech/android-push/device` with the service session. It is removed again when notifications are turned off, the user logs out or the service is removed;
  - the session checks (`/api/auth/session`) and notification previews (the bot's name and the start of its reply: `/api/bots`, `/api/threads/<id>/messages`). These are read from the service, not from the push service.
- **To Google (Firebase Cloud Messaging), only after the user turns bot notifications on:**
  - Firebase installation and registration, which give the token;
  - delivery of data-only messages.

  Firebase starts only then: the init provider is removed and auto-init is off. Analytics collection is off, and there is no Firebase Analytics library.
- **To the push relay that the user's service uses to send pushes:** the FCM token and opaque IDs (service, bot, thread, event) plus a reason (`finished` / `permission` / `attention`). No message text or names.
- **Google's code scanner (Play services):** scans the pairing QR on the device. The app receives only the scanned text.
- **Google SDKs new to the Play editions:** the code scanner brings ML Kit's common library, whose init provider starts with the app. With FCM, Firebase Installations and Firebase's transport come along. Google documents what these SDKs send (usage and performance metrics, installation IDs) on its ML Kit and Firebase data-disclosure pages for the Data safety section; play.7 had none of them.
- **Downloads** from a service page are saved to the device's Downloads.

The Data safety form and both privacy policy pages (`/privacy/play` on assistant-relay.woowtech.io and assistant-relay.apporo.ai) will need to mention:
- that the app opens third-party / user-configured bot services and sends to them what the user does there;
- the push token and IDs, processed by Google FCM and the relay;
- notification previews;
- the QR scanner.

The likely categories are "Device or other IDs" (the FCM token, Firebase installation ID) and the messages and files the user sends to a service. ML Kit's and Firebase's own disclosures (usage and diagnostics) need checking as well. Whether that counts as collected or shared depends on who runs the service and the relay, which is the owner's decision.

## Apporo-specific points to confirm

These are left as on main, not guessed:
- `bot_push_title` is "WOOWTECH Bot", the notification title when no bot name is known. `bot_services_add` is "Add woowtechbot service" / 「新增 woowtechbot 服務」.
- The push HTTP calls send `User-Agent: Mozilla/5.0 WOOWTECH-Assistant`.
- Which Firebase project Apporo's pushes use, and whether Apporo users pair with the same woowtechbot servers.
- Apporo's privacy policy page needs the same additions.

## Tests and CI

- Unit tests as listed above. `WoowtechManifestTest` now expects Firebase's init provider among the removed components, allows the unexported woowtechbot activities beside the browser entry, and checks that both Play flavors declare the same unexported woowtechbot components with Firebase auto-init and analytics off.
- The woowtech workflow also builds the Apporo Play release APK and bundle (artifact `apporoplay-apk-<sha>`) and prints each release APK's merged permissions and components.
- The known Play baseline failures (PR #71, #75, #81) are unchanged:
  - app (Android): only the three `StringResourcesTest` tests. The new strings are in `bot_*` files, which that test and `tools/i18n` do not read.
  - cli (Python): the translation resource check fails as before.
  - english-runtime: fails as before.
