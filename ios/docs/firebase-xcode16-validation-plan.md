# Firebase dependency graphs for the Xcode regression matrix

Status: **isolated experiment, not run**. A separate XcodeGen spec, read-only
preflight and restricted GitHub workflow now exist; no second lockfile has been
resolved or validated, and the existing Xcode 16.4 lanes remain broken at package
resolution. Do not treat this candidate as an implemented CI fix or acceptance.

`project-xcode16-validation.yml` inherits the production project, changes the
Firebase pin to 12.11.0 and adds `SUPPORTED_PLATFORMS: iphonesimulator`. The
XcodeGen merge test verifies the rest of the resolved spec and both Firebase
products remain unchanged. A build-setting override can bypass that platform
setting: it is not a signing or release security boundary. Only the separate
PR/manual experiment selects this file. Existing CI and release entry points do not.

`scripts/firebase_xcode16_candidate.py --sdk iphonesimulator` is a read-only
preflight that checks the actual `xcodebuild -version`, the explicitly supplied
SDK, the presence of the separately named lock, the Firebase version/source/tag
revision and basic pin structure. It rejects missing or mismatched inputs and
labels a passing result `unverified-candidate`. It does **not** prove the spec,
lock provenance, a complete or safe dependency graph, package checksums,
compatibility, or device/release isolation. Fixture locks used in unit tests are
not candidate lockfiles. The actual legacy lock remains absent from the repository.

### Restricted GitHub experiment

`.github/workflows/ios-firebase-xcode16-candidate.yml` invokes
`ios/scripts/firebase_xcode16_runner.py` for restricted `pull_request` events and
`workflow_dispatch`, separately from the existing matrix and release jobs. The
PR job is limited to PR #89 in `WOOWTECH/woowtech_mika_smart_app`, head from the
same repository and `ios/team-1129/voice-keep-active`, base
`ios/team-1129/codex-integrate`, the listed candidate-related paths, and
opened/synchronize/reopened. The job checks these values again before downloads.
GitHub's `branches` filter applies to the **base**, while the job condition
checks the head. A nonmatching PR may still create a skipped workflow check; do
not make this candidate a required check. GitHub evaluates PR path filters on
the cumulative PR diff, not just the most recent commit, so an unrelated later
commit can retrigger it while a listed path remains in that diff. GitHub also
limits the number of changed files considered for path filtering.

For PR events the default checkout uses GitHub's merge ref and `GITHUB_SHA` is
the synthetic merge commit. The runner requires `refs/pull/89/merge`, matches
checkout `HEAD` to `GITHUB_SHA`, and checks its two ordered parents against the
event's base and head SHA. Checkout fetches depth 2 to allow this check. If the
merge ref or event becomes stale, a parent is unavailable, or the PR has merge
conflicts, the job fails closed or GitHub does not start it; inspect the event
and rerun a current revision. Status records merge, base and head SHAs, never
the full event payload. [GitHub documents PR merge checkout](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#how-the-merge-branch-affects-your-workflow).
In the read-only 2026-11-30 PR #89 snapshot, merge commit
[`018b69bf`](https://github.com/WOOWTECH/woowtech_mika_smart_app/commit/018b69bf1eb2f4b484ef753f228c8b7ca1b5386f)
had ordered parents `d8d2e46fa3cc266e8187e462aa541b7d163c89f3` (base) and
`7939127b125da6147ca948e3cc7d7055339862e6` (head). These are evidence for that
snapshot, not constants for future events.

The workflow must first be included in PR #89's head to run there. For manual
dispatch, GitHub additionally requires the workflow on the default branch;
an authorized operator can then select a trusted ref in Actions (or use
`gh workflow run ios-firebase-xcode16-candidate.yml --ref <trusted-ref>`).
This document does not authorize pushing, merging or dispatching it.
See [GitHub's workflow syntax](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#onworkflow_dispatch).

The job uses GitHub-hosted `macos-15`, checks `xcodebuild -version` is 16.4 and
selects exactly one available iPhone 16 on iOS 18.5. It installs the same pinned,
checksum-verified XcodeGen release as the repository's other workflows. It
generates into a unique runner-temp directory, initially resolves Firebase
12.11.0 there, saves the resulting candidate lock as evidence, performs basic
preflight, and re-resolves with `-onlyUsePackageVersionsFromResolvedFile`.
It verifies lock bytes after resolution, app build and one selected XCTest; the
app and test use Debug and simulator SDK with `CODE_SIGNING_ALLOWED=NO`. An xcresult
summary and the exact completed test line must both prove one pass, zero skips,
failures and expected failures. This one test checks the mechanics of the graph
and is **not** the full iOS regression matrix or a Firebase delivery test.
The [macOS 15 runner image inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md)
lists Xcode 16.4 and iOS 18.5 as of this review; hosted images may change.

Each phase has a time limit and its own log. `status.json` distinguishes a
command timeout from a nonzero command exit and records its phase; an error in a
download or resolution phase can be network-related, but is not automatically
classified as network failure. The job attempts to upload status, logs, candidate
lock and xcresult even after a failed step. A runner or job cancellation/timeout
can prevent artifact upload; absence of evidence is not success. Inspect the
Actions job outcome and phase logs. Candidate lock provenance, revisions,
checksums and transitive tools requirements still need review before use.

The job has only `contents: read` and checkout does not persist credentials.
GitHub automatically provides its scoped `GITHUB_TOKEN` to the checkout action;
no user secrets, signing credentials, release job or cache action is referenced.
Git config and interactive prompts are disabled. Flags direct package checkouts,
support cache, generated project and DerivedData to the unique temporary folder;
the repository cache is disabled. Whether every Xcode 16.4 subcache obeys those
flags remains to be verified on the hosted runner. The job checks the checkout matches the
event SHA and remains clean. The artifact contains evidence, not package
checkouts or build products. A hosted runner executes downloaded package code;
this isolation is not a substitute for reviewing that code or its network access.
The experiment is unrun: Xcode 16.4 support for every flag, simulator availability,
network timeouts, graph resolution, app build, XCTest, and artifact upload have
not been established by local fixture tests.

The filters restrict when this checked-in job runs; they are not a security
boundary against someone who can change the trusted PR head, workflow or scripts.
Same-repository PR code and dependencies execute on the hosted runner, so protect
the branch and review changes. No user secrets are supplied, but GitHub's scoped
read-only checkout token and the allowed outbound network remain available to
the job's actions. This is not an isolated environment for untrusted code.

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
