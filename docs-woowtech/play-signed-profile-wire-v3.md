# Play signed-profile wire v3 test candidate

This isolated branch descends from Play `0d5b253257c5fc6db82017c2b5b2191a35e66f62`.
The test-only Tink candidate, instrumentation, validator logic, schema and
original vector bytes match Direct PR 109 head `146852010e06e691c0541dc0034dffb187dc7d21`;
Play uses a separate opt-in source path and application ID.
Schema SHA-256 is `3b2a7f3064230f0983135f7d98186865645e5ca5d1495de7d88d8aaf70a23983`;
vector SHA-256 is `8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268`.
The test key is present only in test resources/assets. No release key or trust
store is installed. `-PprofileWireTests` adds `src/profileWireTest` only to
`androidTest` and enables the test-only Tink dependency. Other Play device
jobs omit that property, so their test sources and dependency graph do not
include this candidate. It has not been enabled in the app.

The separate `.github/workflows/play-signed-profile-device.yml` does not alter
the existing Play pairing device workflow. It builds `:app:assembleWoowtechDebug`
and `:app:assembleWoowtechDebugAndroidTest` with `-PdocumentAcceptanceTests`
and `-PprofileWireTests`.
The app and test APKs are uploaded from `app/build/outputs/apk/woowtech/debug/*.apk`
and `app/build/outputs/apk/androidTest/woowtech/debug/*.apk`, along with the
test dependency report. The profile jobs download only this SHA-specific artifact
and run the known-answer test and 76 vectors on disposable API 35/36 emulators.

Play's `woowtech` flavor has applicationId `io.woowtech.assistant`; no test
applicationId override or debug suffix applies here. The expected component is
`io.woowtech.assistant.test/androidx.test.runner.AndroidJUnitRunner` targeting
`io.woowtech.assistant`. The runner checks the installed component and rejects
Direct's `io.woowtech.agent` component. This is derived from build configuration;
the generated APK manifests and actual component still require GitHub validation.

The runner requires the pinned Tink dependency report and strictly validates
the backend known answer, message/signature/key/SPKI negative controls, 77
ordered test identities and 76 matching expected/actual vector records.
Missing backend, NOT_RUN, skipped/missing/duplicate vectors, mixed identities,
wrong component and malformed receipts fail. Platform JCA SPKI support is
diagnostic; the tested Tink backend must itself pass. API 30/33 have not been
tested by this matrix. No Android test result is claimed until CI runs.

Direct run `46608240077` has completed: both API 35 and 36 filtered receipts
show 76 distinct vectors, zero expected/actual mismatches, and passing Tink
known-answer controls. Both report `platformSpki=false`. Those results are for
Direct, not evidence that Play's own APK and instrumentation wiring executed.

The test-only dependency and supply-chain review limits are detailed in
`tools/signed-profile-wire-v3/TINK-TEST-CANDIDATE.md`. Tink's POM transitives
are excluded from this candidate, and its shaded protobuf and license notices
are documented. CI records the resolved test graph and verifies the pinned jar
digest; the existing graph is not fully locked or reviewed here. No local
Gradle, device, emulator or production server is used.

Verifier success grants `operations=[]`, `fullWorkspace=false` and no runtime
attestation. A signed image digest is not proof of a running image, and
`environmentId` remains outside the signature. A trusted clock, real execution
deadline, non-reentrant host lock, durable counter, session binding, approved
release key and confirmed production endpoint remain unimplemented prerequisites.
