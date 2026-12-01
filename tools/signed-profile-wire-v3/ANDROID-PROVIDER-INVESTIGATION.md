# Android Ed25519 investigation: 2026-12-01

Historical investigation. The later test-only implementation and its review
limits are described in [TINK-TEST-CANDIDATE.md](TINK-TEST-CANDIDATE.md).

## Observed GitHub emulator failure

Direct run [46601321349](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46601321349),
merge checkout `8f24573ccd7dcb1a138b4aebc7c71d7a54192e6b`, head
`bfc241fce03b1fc8dc80391a860d5481d8dbabc6`: both
[API 35](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46601321349/job/142485386509)
and [API 36](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46601321349/job/142485386538)
booted and ran instrumentation. The filtered artifacts each contain 77 provider
records and 76 distinct vector records. All 76 actual results are `NOT_RUN`;
their expected results are nine `verified-no-capabilities` and 67
`PROFILE_UNVERIFIED`. None is an Android vector pass. The provider known-answer
test fails: `candidateValid=false`, `candidateTampered=false`, and
`spkiPass=false`. AndroidNSSP, AndroidOpenSSL, CertPathProvider,
AndroidKeyStoreBCWorkaround, BC and HarmonyJSSE report Ed25519 KeyFactory
`NoSuchAlgorithmException`; AndroidKeyStore rejects SPKI import with
`InvalidKeySpecException`. This is evidence for these emulator images, not for
every vendor device or API version.

The verifier currently requires one platform JCA provider to import the SPKI
and verify Ed25519. Hence it fails closed for these images; a desktop JVM pass
does not repair or validate that Android behavior. The validator's subsequent
invalid-start messages were cascading diagnostics after status `-2`, not a
test-name format problem. The validator now consumes a matching failure for
diagnostic continuation but still records it as failure, never as a pass.

## Candidate for review, not an added dependency

Investigate `com.google.crypto.tink:tink-android:1.24.0` from Maven Central.
The [upstream release](https://github.com/tink-crypto/tink-java/releases/tag/v1.24.0)
is tagged `v1.24.0`, commit `e0367100a393d8d08bdd9a24a3c33d9d3fa1001b`.
The annotated Git tag object is `284b678cb7bd017236a93f996309e5a80205b91d`;
GitHub reports it unsigned. The Maven Central jar obtained for inspection was
3,508,938 bytes, SHA-256
`86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e`.
This is an observed digest, not independent publisher authentication. Verify
release provenance, signatures/checksums, transitive dependencies, license,
security advisories, reproducibility and lock/verification policy before use.
The published POM lists AndroidX annotation 1.8.2, jsr305 3.0.2, Gson 2.13.2,
and error-prone annotations 2.41.0. Check resolution against the app; none is
added here. The library is Apache-2.0.

[Google's setup documentation](https://developers.google.com/tink/setup/java)
states Android is fully supported from API 24, while actual device compatibility
remains to be tested. Tink's [1.24.0 Ed25519 implementation](https://github.com/tink-crypto/tink-java/blob/v1.24.0/src/main/java/com/google/crypto/tink/subtle/Ed25519Verify.java)
has a pure Java path and verifies raw signatures. Its
[public key object](https://github.com/tink-crypto/tink-java/blob/v1.24.0/src/main/java/com/google/crypto/tink/signature/Ed25519PublicKey.java)
supports 32-byte keys and `NO_PREFIX`, which is necessary for these existing
wire signatures. This is an investigation, not proof of Android compatibility
or approval of a crypto dependency. Review the exact public API, its restricted
API annotations, implementation behavior, and how the primitive is acquired.
Do not copy or implement cryptographic primitives locally.

## Proposed repair and retest after dependency review

1. Keep the existing exact RFC 8410 SPKI length/header checks; only then extract
   the 32-byte public key for a reviewed Tink `NO_PREFIX` verifier. Preserve
   exact payload and signature bytes, length limits, key selection and fail
   closed behavior. Do not change the signed wire format or trust store.
2. Adapt the instrumentation known-answer probe to exercise the **actual**
   chosen backend and SPKI-to-key path, not require a separate platform JCA
   Ed25519 provider. Keep backend identity and independent positive, tampered
   message/signature, malformed SPKI and missing-key controls. Design the
   receipt fields and strict validator together, preserving run/test/PID/tag,
   ordered statuses and all 76 expected/actual checks. Missing or failing
   backend remains a failing job with `NOT_RUN`, never a pass.
3. Pin and verify the approved artifact and transitives; run the existing
   offline JVM vectors/boundary tests plus backend-specific negative tests and
   Android SDK compilation. Then, after integration, use new GitHub API 35 and
   36 emulator jobs and inspect both full job logs and filtered receipts. Run
   API 30 and 33 separately to establish older-platform compatibility; do not
   assume support from API level alone. No old job rerun has been requested.

The candidate is not connected to a product handler; operations remain empty
and `fullWorkspace=false`. `environmentId` remains outside the signed payload;
an image claim is not runtime attestation. Trusted clock, durable monotonic
store, production public keys and endpoint remain unimplemented/unconfirmed.
