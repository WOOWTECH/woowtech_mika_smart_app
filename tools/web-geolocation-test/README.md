# Play WebView geolocation integration candidate

This candidate combines Play external-navigation guard `027f7be555c6d72f899fffceb3e193a760be9e08`, media lifecycle `2440dc186db45bbb70c0795d6e3d43119812a652`, and the geolocation prewire `005723c3ff477c95622cf3fad90e86d6a50001cd`. See `docs-woowtech/PLAY_WEB_GEOLOCATION_CANDIDATE.md` and the exact GitHub run results for integration status.

The JVM helper suite tests controller decisions independently. The dedicated CI build generates disposable HTTPS test identity and injects synthetic-only trust in debug builds for both Play flavors. Instrumentation tests real product WebViews and Android permission UI on hosted emulators with artificial location fixes, not physical location or a real website. A controlled stale-result replay does not prove Android actually delivers a late callback in that sequence. No test executes an actual production HA, external account, device, signing credential or release.
