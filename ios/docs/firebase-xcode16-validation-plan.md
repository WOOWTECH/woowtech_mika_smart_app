# Firebase dependency graphs for the Xcode regression matrix

Status: **isolated candidate, not enabled**. A separate XcodeGen spec and
read-only preflight now exist; no second lockfile has been resolved or validated,
and the Xcode 16.4 lanes remain broken at package resolution. Do not treat this
candidate as an implemented CI fix or an acceptance result.

`project-xcode16-validation.yml` inherits the production project, changes the
Firebase pin to 12.11.0 and adds `SUPPORTED_PLATFORMS: iphonesimulator`. The
XcodeGen merge test verifies the rest of the resolved spec and both Firebase
products remain unchanged. A build-setting override can bypass that platform
setting: it is not a signing or release security boundary. No workflow or
release entry point selects this file, and the candidate does not generate a
project, invoke a build or resolve packages.

`scripts/firebase_xcode16_candidate.py --sdk iphonesimulator` is a read-only
preflight that checks the actual `xcodebuild -version`, the explicitly supplied
SDK, the presence of the separately named lock, the Firebase version/source/tag
revision and basic pin structure. It rejects missing or mismatched inputs and
labels a passing result `unverified-candidate`. It does **not** prove the spec,
lock provenance, a complete or safe dependency graph, package checksums,
compatibility, or device/release isolation. Fixture locks used in unit tests are
not candidate lockfiles. The actual legacy lock remains absent, and the tool is
not wired into CI.

## Evidence and coverage

The production project `project.yml` specifies Firebase 13.2.0 and links both
FirebaseCore and FirebaseMessaging. Its checked-in graph is
`Configuration/BotFirebase-Package.resolved`. The Firebase 13.2.0 manifest
requires Swift tools 6.2 and checks for Swift 6.2.3 / Xcode 26.2 or later:
[13.2.0 Package.swift](https://github.com/firebase/firebase-ios-sdk/blob/13.2.0/Package.swift).
An Xcode 16.4 lane cannot resolve that manifest unchanged.

Firebase 12.11.0 is a candidate for *simulator validation only*: its
[SwiftPM requirements](https://github.com/firebase/firebase-ios-sdk/blob/12.11.0/SwiftPackageManager.md)
state Xcode 16.2 or newer, and its
[manifest](https://github.com/firebase/firebase-ios-sdk/blob/12.11.0/Package.swift)
declares Swift tools 6.0. The locally cached upstream tags resolve to
`52548902007e7beda99fcdca31f62eccc4befe38` for 12.11.0 and
`efad2b784dfae43404dc1fcfdf272981b235e71f` for 13.2.0. These facts do not
prove that 12.11.0, its transitive versions, or the app compile on Xcode 16.4.

The test matrix must retain every existing Xcode version, runtime, device,
shard, selector, and security check. Using 12.11.0 on Xcode 16.4 means those
lanes exercise a **different Firebase SDK**: they cannot establish Firebase
13.2 behavior on iOS 17/18. Xcode 26.2 lanes must continue to test 13.2, and
the FCM production path remains governed by the production graph. Any
acceptance report must disclose this difference; matching test counts alone
are not equivalent SDK coverage.

## Proposed isolation

1. Keep `project.yml`, `project-woowtechbot.yml`, the production lockfile,
   signing/archive/export, and FCM application code on 13.2.0. Never select a
   validation graph from release code based on an ambient environment variable.
2. Introduce a separate XcodeGen specification for simulator validation,
   explicitly pinning Firebase 12.11.0 while retaining FirebaseCore and
   FirebaseMessaging and the same app/test targets. Generate a separate,
   checked-in `Package.resolved` with Xcode 16.4 itself. Review every resolved
   revision, source URL, binary checksum and transitive tools requirement;
   verify the resulting lock can be consumed without automatic updates. Do not
   fabricate the lock from upstream tags or copy the 13.2 transitive graph.
3. Select the validation specification and corresponding lock only at explicit
   simulator CI entry points. Detect the actual Xcode version; reject unknown
   versions, missing/mismatched locks, and non-simulator invocations rather
   than silently falling back. Keep `-onlyUsePackageVersionsFromResolvedFile`
   for resolution and builds. Disabling package/plugin validation, removing
   Firebase products, or substituting stubs is not an acceptable shortcut.
4. Use isolated generated projects and package/DerivedData directories for
   graph generation and verification. Bind portable build artifacts to the
   selected Xcode, source commit, graph identity and checksum. Avoid mutable
   shared caches or cross-toolchain artifact reuse. Ensure release and signed
   paths cannot select the validation graph, including when configuration is
   overridden on the command line; a project-level platform setting alone is
   not a sufficient release boundary.

The selection must cover the full-regression portable builds and focused
simulator jobs in `ios/.github/workflows/ios.yml`, the hosted iOS 17 path in
`release-ios.yml` / `scripts/release_ios17.py`, and the separate live model and
live MCP workflows. Preserve the generated root workflows with
`scripts/sync_monorepo_workflows.py`. The unsigned device job and signed
release jobs must continue using the production graph. Self-hosted iOS 17
validation must choose according to its actual supported toolchain or fail
closed. Live workflows must not be run merely to generate a lockfile.

## Validation required before enabling

- Unit-test selection and fail-closed behavior, graph/manifest mismatches,
  missing and duplicate pins, unsupported toolchains, simulator-only access,
  unchanged production generation, and preserved matrix/shard inventory.
- On a runner with sufficient space and Xcode 16.4, resolve the candidate graph
  in an isolated project, inspect and commit the generated lock, then re-resolve
  using only that lock. Build the app and test bundle and run the existing
  iOS 18 compact/large and iOS 17 simulator scopes; retain logs and results.
- On Xcode 26.2, verify the production graph and the existing current-device
  and iPad lanes, plus the unsigned device validation, using Firebase 13.2.
  Confirm signed release generation still selects 13.2 without executing a
  release, publishing, or contacting FCM.
- Review the 12.11.0 dependency and security posture and disclose the legacy
  graph's lifetime and ownership. Any real live-service or FCM verification
  requires its separate established authorization and cannot be inferred from
  fixture UI tests.

The previous local draft was not validated and was not applied as-is: it has no
Xcode 16.4-generated lock and its project-level simulator restriction alone does
not prove release isolation. This candidate intentionally stops before CI
selection until the missing lock and isolation/acceptance checks are available.
