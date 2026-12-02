# Play geolocation prewire candidate

Based on Play `d56508987cb2bfc7a917a374ff7f011370cfc32b`; standalone controller, Android adapter, texts and synthetic test sources originate in Direct `da51ea902364a971689d20575da9219ff587f0e7`. `BotServiceActivity` is intentionally unchanged. It disables WebView geolocation and rejects prompts. Neither site nor Android permission flow is wired in this candidate; no product location capability is claimed. The two Play flavor manifests declare coarse foreground location in preparation for a later integration.

The CI helper job runs the synthetic JVM controller tests. The build job compiles both Play debug APKs and the prepared woowtech instrumentation source, then checks each actual merged APK manifest for coarse location and the absence of fine/background location. Neither job tests a website or a running Android permission prompt.

The copied HTTPS emulator instrumentation class is marked `@Ignore`: it relies on Activity integration and a synthetic-only HTTPS resource overlay that do not exist on this branch. Before enabling it, integrate with the final external-opening changes, configure a disposable CI-only test CA overlay (never release trust), and adapt the harness to each intended Play flavor. Then run consent/deny, lifecycle/watch, external opening, fullscreen, media and picker regression tests against the resulting fixed integration head. The temporary fixture generator is restricted to GitHub CI and is not run by this workflow.

The intended adapter checks explicit origin consent, selected WebView/profile/document generation, coarse-only Android permission, expiry and cancellation. Actual Play UI, WebView, OS permission, real device, physical location and production services remain untested here.
