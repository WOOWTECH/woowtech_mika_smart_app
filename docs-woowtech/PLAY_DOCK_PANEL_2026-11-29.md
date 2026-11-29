# Play edition: inbox docking like the site and the bot panel (2026-11-29, play.7)

On 2026-11-29 the owner approved bringing two Direct edition changes to the Play edition (io.woowtech.assistant) as play.7. Both are on main: PR #78 is 6fcc5382 and PR #79 is 95553c49, with the later fix 35bdec79 ("below 768 it always covers the chat"). The combined change is `git diff 3e2a1412 95553c49`, where 3e2a1412 is main before PR #78. This branch applies it on top of the Play trunk 760c3826, which already has PRs #71 and #75.

| Item | Direct edition | Play edition |
| --- | --- | --- |
| Inbox docks from a 768 dp window, 280 dp wide (was 1100 and 360), like the site's sidebar | PR #78 | Same code |
| Docked on a phone in landscape, each column keeps the insets of its own edges: the inbox grows by its start inset, the chat clears its end edge | PR #78 | Same code |
| Bot panel opened from the chat header's name pill: docked from 768 dp while the chat keeps 400 dp, floating otherwise, a full page below 768 dp (`Adaptive.panel`) | PR #79, 35bdec79 | Same code |
| Panel rows: ⚙ settings and ✕; icon and name (name and icon editor); Details (model, conversations, suggestions, find in conversation, files); Library (memory and skills with counts); Computer (website sign-ins, MCP servers) | PR #79 | Same rows: every target exists on the Play edition |
| `Route.WebLogins`, the website sign-ins page on its own; 技能 opens the memory page on its Skills segment | PR #79 | Same code |
| 這台裝置 / this device on tablets for the Computer tab's note (sw600dp) | PR #79 | Added to `values-sw600dp/bot_tablet.xml` and `values-b+zh+Hant-sw600dp/bot_tablet.xml`, as PR #75 did; `app/brand.gradle.kts` copies the Chinese one into `values-b+zh+Hans-sw600dp` and `values-b+yue-sw600dp` |

The suggestions are the empty chat's own, which on the Play edition are its Play examples (`ChatCopy.examples`).

Not brought over, because the Play edition has no woowtechbot services and no emulator workflow:

- the woowtechbot device tests `BotPanelDeviceTest`, `BotPhoneLandscapeDeviceTest` and the `BotTabletLayoutDeviceTest` changes;
- `woowtech/tools/woowtechbot-device-test.py`;
- `.github/workflows/woowtechbot-device.yml`.

No panel row was left out.

## How

- `git apply --3way` of the combined diff, limited to the files the Play edition has.
- `ChatDrawer.kt` and `MainActivity.kt` were resolved by hand. They keep the Play edition's parameters and routes, with no services, notifications or update dot, and add only the panel's three destinations (`onBotModels`, `onBotSkills`, `onBotWebLogins`) and the check.
- `BotUiHistory.kt` applied cleanly. It differs from main only in the Play edition's own top row (⚙ and ＋) and the host's parameters without services.
- After the port, these files are byte for byte the same as on main (95553c49):
  - `BotUiPanel.kt`, `BotUiProfileEditor.kt`, `Adaptive.kt`, `Navigation.kt`;
  - `bot_ui_strings.xml` (English and Traditional Chinese);
  - `AdaptiveTest`.
- The Apporo Play edition (`apporoplay`) shares this code, because `botUiEnabled` is `PLAY_EDITION`. Its version is unchanged.

## Tests

- **Unit tests:** `AdaptiveTest`, as on main. Docking from 768; the panel docks at 1000 with the inbox docked, floats at 999, 810 and 800, and covers at 411, 744 and 767.
- **Device tests:** the same code ran on the Direct edition's GitHub emulators in PR #79, on API 35 and 36 and a Pixel Tablet. Covered:
  - phone portrait: full page, tabs, a suggestion sent;
  - phone landscape: floating, closed by a tap beside it;
  - tablet landscape: docked, the composer ending where the panel begins;
  - tablet portrait: floating.

## Version

play.7: versionCode 7, versionName 0.1.37-play.7. CI builds the unsigned release bundle. Nothing goes to Google Play until the owner has seen it.
