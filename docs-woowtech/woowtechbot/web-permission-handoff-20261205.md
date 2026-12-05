A website permission prompt and Android file chooser can arrive in the same main-loop turn. The Direct candidate now refuses file picking while a location/media permission is pending, and refuses location/media requests while a file picker is in flight. Denials settle the original callback; existing granted-permission draft warnings remain.

The product change is the narrow Activity admission patch from Play `58fc6f8d6f118a95396461b01fc3c83599c99b58`, applied to Direct `698499b23622f8790f018329bb232e68af7b8437`. Direct diagnostics and edition-specific behavior remain. This does not change pairing, the accessibility workaround, or navigation.

The exact geolocation instrumentation source and fourteen controller unit tests are shared with that Play candidate. The new ordering case invokes actual product callbacks in a controlled main-loop order. It checks an actual pending website consent, immediate denial without a chooser, then a real system chooser followed by synthetic location/camera callbacks. One real Back must return to the same WebView, document timeOrigin, nonce and seeded draft; callbacks must settle once. No camera opens, and synthetic callback ordering does not establish browser gesture admission or hardware behavior.

`.github/workflows/direct-web-permission-handoff.yml` builds separate Direct APKs and runs eight exact methods on API35/36 with trusted disposable HTTPS and synthetic location fixes. It includes the five existing location paths, the new ordering case, site-media denial and picker-cancel regression. It packages both required TLS asset paths, uses the existing bounded between-case process barrier and independently verifies methods and cleanup. Fresh data is used between cases, never to retry a failure within a case. Per-method teardown now aggregates registry, Activity, picker, server and monitor errors.

No runtime result is claimed by this commit. Play c0ab seven-case results are not Direct acceptance. POCO hardware, actual TalkBack gestures and release signing remain separate. Location-granted pages still reload on background/leaving to stop watches; this may discard unsaved DOM state. Sharing/file picking first offers return-to-save or explicit reload.
# Dependency-seed recovery

Run47454143598 on67f116b7 stopped before APK compilation and device tests: nine
Maven coordinates were reported missing after restoring only the original main
dependency seed. No HTTP status was recorded, so this is not attributed to403/429
or to the permission fix. The first build from that seed now uses Gradle's
`--refresh-dependencies` and `--info` to invalidate cached missing-module metadata
and retain repository diagnostics. This is a controlled recovery attempt, not a
proven explanation of the original failure. Complete successful branch caches
retain their existing offline path. Versions, repositories, checksums and the
existing bounded429 retry policy are unchanged. The failed run remains evidence;
new runtime results must come from the new source.
