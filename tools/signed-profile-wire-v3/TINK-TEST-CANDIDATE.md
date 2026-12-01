# Tink Android test-only candidate

This branch is for independent review and emulator testing, not integration.
`BotSignedProfileVerifier`, `BotProfileJson`, and `BotProfileCommit` are now
in the opt-in `src/profileWireTest` directory, added only to `androidTest`
when `-PprofileWireTests` is supplied; their production source files are removed. There is no
product handler or production trust root. Only the test APK receives Tink and
the test key. The candidate retains empty operations, `fullWorkspace=false`,
no runtime attestation, unsigned `environmentId`, and the documented lack of
trusted clock, durable store, production key and endpoint.

The reviewed low-level call is `Ed25519Verify(raw32).verify(signature, data)`.
Tink 1.24.0's raw-key constructor implements the pure Java no-prefix path; the
candidate checks all 44 SPKI bytes' structure (12-byte RFC 8410 header and
32-byte key), exact 64-byte signature length, and original payload bytes before
calling it. Exceptions reject. This is not the higher-level partial-key API.
The unchanged fixture SHA-256 is
`8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268`.

The only newly declared candidate dependency is strictly pinned
`com.google.crypto.tink:tink-android:1.24.0`, with POM transitives disabled.
The CI task checks exactly one Tink module on the test runtime classpath,
requires the jar SHA-256
`86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e`,
and fails if any Tink artifact appears in the app debug or release runtime
classpaths. CI records the complete resolved test runtime artifact list; that
pre-existing app/test graph is not locked or claimed reviewed here. The pinned
jar's POM normally declares AndroidX annotation, jsr305, Gson and error-prone
annotations; those POM edges are excluded, not asserted to be absent from the
rest of the existing test graph. The raw primitive passed a desktop run with
only the pinned jar and standard runtime. Android compatibility requires the
actual emulator tests.

The jar contains relocated `com.google.crypto.tink.shaded.protobuf` classes.
Upstream [shading rules](https://github.com/tink-crypto/tink-java/blob/v1.24.0/jar_jar_rules.txt)
and [build module](https://github.com/tink-crypto/tink-java/blob/v1.24.0/MODULE.bazel)
identify protobuf 33.6 / Java 4.33.6 as a source build input. The jar's observed
digest does not independently prove its full build provenance or embedded
component version. Tink's Apache-2.0 and protobuf's BSD-3-Clause license texts
and a test notice are included as test APK assets. Review all licensing,
transitives, build inputs, artifact provenance and advisories before any use
beyond this isolated candidate; this is not a complete supply-chain review.

Instrumentation requires the actual Tink backend to accept the known answer and
reject a tampered message, signature, key, SPKI and short signature; it records
platform JCA SPKI support separately as diagnostic information. A missing or
failing backend produces `NOT_RUN` and a failing job. Strict receipts require
the exact backend ID, all positive/negative controls, matching run/test/process
identity and 76 distinct expected/actual results. GitHub API 35/36 execution is
still required; API 30/33 must be measured separately. The dependency report
and filtered receipt are evidence only after those jobs actually run.
