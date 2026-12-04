# Independent Play Gboard verification

This branch keeps Play product source at `f76f3e722bad1f9ce66b74bcde251ae89d825e85` and adds Android instrumentation fixtures, receipt auditors and a manual GitHub workflow. It changes no application, debug host, signing or version configuration.

The workflow builds the Play `woowtech` variant with `documentAcceptanceTests` and `devInstall`. The test APK requires `BuildConfig.PLAY_EDITION` and the runner admits only `io.woowtech.assistant.dev` on a disposable API 35 emulator. These APKs are emulator QA artifacts, not releases or POCO installation candidates.

`editing-and-emoji` selects four independent methods: traditional Chinese editing and the actual Gboard emoji panel, each in contenteditable and textarea. Each method uses a fresh AVD and the installed Gboard and TalkBack. The three Gboard helper files match Direct experiment `e4c1d36370cc752d5e82803e5a98de3bfcd40ff1`. The Play fixture contains only the required Gboard support; it does not import that branch's native focus or host lifecycle experiments.

Clipboard is a separate, explicit cohort. Direct e4c1d363 run 47317251287 failed both clipboard cases: editor stopped at enable activation, while textarea reached history cleanup after delivery. Neither is a completed clipboard pass. Play runtime results are pending; no Direct result substitutes for them.

Receipts must bind the exact source, APK hashes, method, field, keyboard stages and four live TalkBack observations, followed by QA process shutdown and six restored settings. JUnit success alone is insufficient. Gboard language and history preferences live only in the disposable AVD; the workflow does not claim to restore its private application preferences.

UiAutomation issues the actions while TalkBack remains bound. This does not establish spoken output, TalkBack gestures, physical POCO behavior, live DOM composition activation, or resolution of the intermittent missing WebView accessibility subtree.

Local validation before dispatch: Play selector/admission 6, editing auditor 16, panel auditor 43, existing instrumentation parser 13; all passed. YAML parsing and `git diff --check` passed. Runtime compilation and cases require their own GitHub results.
