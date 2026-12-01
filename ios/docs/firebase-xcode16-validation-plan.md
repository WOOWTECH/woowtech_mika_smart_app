# Firebase dependency graphs for the Xcode regression matrix

Status: **CI integration candidate, not yet run**. The Xcode 16.4 graph has
passed an isolated simulator smoke test; the proposed full-regression and
focused CI integration in this branch has not run. This is not acceptance of
the full matrix or a Firebase delivery test.

## Evidence for the separate lock

[GitHub run 46435086779](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46435086779)
completed successfully on Xcode 16.4 (16F6). Its PR merge source was
`07756cbe90fb091eb0dee1cf2e9522fd7c2cea54`, with ordered base/head parents
`d8d2e46fa3cc266e8187e462aa541b7d163c89f3` and
`e6d056ce73874e34194d28bb306a18a55eeca382`. The source production spec SHA-256
was `bc59e3f0e2bc7ed8e2cd9fce5074ff58d0b35f9708c1fec9c2bb6e3004db868f`;
the candidate spec SHA-256 was
`f33bcb101ad7c509741a8bb1b3bebab776bdf8a9994195eaf23e5c7cb6513147` (this
branch only changes its comments). The artifact lock is copied byte for byte to
`Configuration/Xcode16Firebase-Package.resolved`, SHA-256
`99174a149e077d6c46e89f8bd2d87c124a8b7dc041ad8596ee6c0fde6f1c4b66`.
It records Firebase 12.11.0 at `52548902007e7beda99fcdca31f62eccc4befe38`
and 12 further fixed source-control pins. The log shows an initial resolution,
locked re-resolution and byte equality after resolution, Debug simulator App
build and test. `CandidateTests.xcresult` reports one pass, no skips or failures:
`AssistantPersistenceTests/BotPushTests/testAndroidCapabilityDoesNotAuthorizeIOSRegistration`
on iPhone 16 / iOS 18.5 simulator. The App build and selected test used
`CODE_SIGNING_ALLOWED=NO`. The test log also shows test targets compiled, but
does not establish the portable `build-for-testing` product or full test execution.
The build/test logs include warnings (including actor isolation and async locking
that become errors in Swift 6 language mode); no error lines or failed build/test
markers were found in those logs. Warning remediation is outside this candidate.

The independent runner checked the actual toolchain, used a temporary project,
package and DerivedData directories, and preserved phase logs, the lock and
xcresult. It did not prove security review of every source, binary checksum or
transitive dependency, nor that every Xcode cache stayed in the specified paths.
The full graph is in the lock; preflight checks fixed HTTPS revisions and the
Firebase identity, source, version and revision, not dependency trust or
completeness. The experiment may resolve a fresh graph on another run; retain
and compare its evidence rather than assuming it recreates these bytes.

## Proposed regression selection

`project-xcode16-validation.yml` inherits `project.yml`, pins Firebase 12.11.0
and sets `SUPPORTED_PLATFORMS: iphonesimulator`. The XcodeGen merge test checks
that everything else, including FirebaseCore and FirebaseMessaging, matches the
production spec. A command-line override can bypass the platform setting; it is
not a release security boundary.

The candidate changes only two simulator entry points in
`ios/.github/workflows/ios.yml` (and its generated root workflow): the full
regression's per-Xcode portable build and manual focused build/test. For matrix
16.4, `ci_simulator_project.sh` verifies the actual `xcodebuild -version`,
preflights the lock, generates the candidate project, refuses a pre-existing
generated lock, and copies the separate lock into the project's SwiftPM
workspace. Relevant Xcode commands use `-onlyUsePackageVersionsFromResolvedFile`
and compare the generated lock with the checked-in bytes afterward. The full
build artifact includes the lock and its checksum; test jobs verify it matches
the source checkout. Test-only jobs consume the Xcode- and source-bound portable
build as before. The 26.2 cases still use `xcodegen generate` and their original
package behavior. Unknown matrix Xcode versions fail rather than silently
selecting a graph. The CI helper is a scoped convention, not a security boundary
for arbitrary invocations or command-line overrides.

The production `project.yml` and `Configuration/BotFirebase-Package.resolved`
remain on Firebase 13.2.0. Release, archive, unsigned iPhoneOS, and signing
entry points do not select the legacy graph. Preflight, matrix, simulators,
selectors, shards and aggregate acceptance remain unchanged. Xcode 16.4 lanes
exercise Firebase **12.11**, so they cannot establish Firebase 13.2 behavior on
iOS 17/18. Xcode 26.2 runs continue exercising the production graph. The legacy
graph needs an owner, support lifetime and dependency/security review.

The separate iOS 17 hosted validation and live-model/live-MCP workflows also
select Xcode 16.4 and currently generate the production project. They are not
changed by this candidate and can still fail Firebase package resolution. Their
integration requires separate review of their security, simulator, test and
release boundaries. Do not run live-service jobs merely to validate this change.

## Remaining acceptance work

- Review the candidate lock's 13 sources, revisions, binary checksums, upstream
  trust and support posture. Version pinning alone is not dependency review.
- On an authorized GitHub runner, run the unchanged full matrix including the
  16.4 compact and large simulator cohorts, all exact UI/core shards and the
  aggregate gate. Verify the locked build-for-testing, artifact transfer,
  checksum and lock equality, simulator signing behavior, results and timeouts.
- Run representative focused 16.4 jobs and verify all project commands keep the
  lock. Verify Xcode 26.2 current and iPad lanes and unsigned device validation
  still use 13.2. Confirm release generation remains isolated without publishing.
- Separately decide and validate iOS 17 hosted/self-hosted and live-service
  paths. Real FCM/APNs behavior, device behavior and signed release are not
  established by the smoke test or local fixture checks.

The restricted independent experiment workflow remains available on PR #89
for same-repository head `ios/team-1129/voice-keep-active`, or through manual
`workflow_dispatch` once present on the default branch. PR path filters inspect
the cumulative PR diff, and unrelated matching-base PRs can create skipped
checks; do not make the experiment a required check. Its checkout token is
`contents: read` and no user secrets are supplied, but same-repository code and
dependencies run with network access. Review and protect the trusted branch.
