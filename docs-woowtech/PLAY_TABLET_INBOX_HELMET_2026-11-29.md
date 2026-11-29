# Play edition: inbox, tablet layout and bubble helmet (2026-11-29)

The owner decided on 2026-11-28 that phones and tablets, Android and iOS, get the same three changes, and that play.6 waits for them ("等平板改好一起送"). The Direct edition took them in PR #72 and PR #73 (woow.31). This branch brings the same code to the Play edition (io.woowtech.assistant), on top of the iOS parity follow-ups (PR #71).

| Item | Direct edition | Play edition |
| --- | --- | --- |
| Inbox: the local history page named 收件匣 and laid out like the website's list | PR #72 | Same code; the top row keeps the Play edition's ⚙ and ＋ only (no services, so no ⇄ and no 🔔) |
| Docked inbox from a 1100 dp window (360 dp), chat beside it | PR #72 | Same code |
| Large screens (`Adaptive`): content at most 720 dp, dialogs 420 dp, sheets a 580 dp window from 600 dp | PR #72 | Same code |
| 這台裝置 on tablets (sw600dp) | PR #72: seven strings | The three of them the Play edition has (`bot_ui_local`, `selfcheck_row_sub`, `relay_device_access_sub`), plus the Play-only `model_self_hosted_note` of the `woowtech` flavor |
| Bubble helmet avatars: ten outlines (circle by default), twelve colours (pearl white with a silver edge), ten expressions | PR #73 | Same code |

Not brought over, because the Play edition has no woowtechbot services: the add-service dialog width (`BotServicesActivity`), the service strings for tablets, and the woowtechbot emulator workflow with its tablet test.

## How

- `git apply --3way` of the two PRs' diffs, limited to the files the Play edition has. Every file applied cleanly except `BotUiHistory.kt`, whose top row was resolved by hand as above.
- After the port, these files are byte for byte the same as on main (e852b78d):
  - `BotUiProfile.kt`, `BotUiAvatar.kt`, `BotUiProfileEditor.kt`, `BotUiSheet.kt`;
  - `Adaptive.kt`, `Page.kt`, `PageParts.kt`, `Icons.kt`;
  - `bot_ui_strings.xml` (English and Traditional Chinese);
  - `BotUiProfileTest`, `BotUiAvatarTest`, `AdaptiveTest`.
- `app/brand.gradle.kts` also copies the tablet wording into `values-b+zh+Hans-sw600dp` and `values-b+yue-sw600dp`, as on main.

## Tests

- **Unit tests:** `AdaptiveTest`, `BotUiAvatarTest` and `BotUiProfileTest`, as on main.
- **Device tests:** the same code runs on the Direct edition's GitHub emulators:
  - API 35 and 36, 22 device tests each;
  - a Pixel Tablet (API 35) walk through the docked inbox, the services window, a dialog's width, portrait and settings.

  This branch has no emulator workflow.

The version stays play.6: the earlier play.6 bundle was never uploaded. The rebuilt bundle is shown to the owner before it goes to review.
