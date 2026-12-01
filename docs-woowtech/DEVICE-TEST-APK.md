# Private Android test APK

The `WOOWTECH test APK (private)` workflow builds the WOOWTECH Direct debug
variant with `-PdevInstall` on a GitHub-hosted runner. It refuses to run in a
public repository or for a fork PR. The current `origin` repository is public,
so this workflow must be run from a private repository containing this commit.
After a successful run, download the
`woowtech-TEST-debug-<source-commit>` artifact from that run's Actions page.
The workflow runs for same-repository pull requests and pushes to its named
branch. Manual dispatch becomes available when the workflow exists on the
repository's default branch; select the desired branch when dispatching it.
It uploads an APK, SHA-256 checksum, source commit and run information, aapt
badging, and apksigner verification. Check the checksum after downloading.
The source commit is the PR head (not the synthetic merge commit) or the push
or dispatch commit. A successful run checks the actual APK package ID
`io.woowtech.agent.dev`, debuggability, test label and signature against the
runner's debug certificate before uploading it. This distinct package ID is
intended to allow installation alongside the release app; device installation
and behavior still need testing.

The debug signing key is generated on the runner and can change between runs.
Do not assume a later artifact can update an earlier test installation or retain
its data. The test build does not establish that workspace is enabled or works;
Firebase client configuration is not provided to this build.

Follow-up: design a separately managed, securely stored test signing identity
if update compatibility across CI runs is needed. Do not reuse the release key.
