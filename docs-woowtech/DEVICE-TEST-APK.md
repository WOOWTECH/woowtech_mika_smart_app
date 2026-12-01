# Android pairing and chat test APK

The `WOOWTECH pairing and chat test APK` workflow builds the WOOWTECH Direct
debug variant with `-PdevInstall` on a GitHub-hosted runner. It accepts
same-repository pull requests and pushes to its named branch. Manual dispatch
becomes available when the workflow exists on the repository's default branch;
select the desired branch when dispatching it. Private repositories and fork
PRs are rejected, so the uploaded source-derived artifact cannot come from a
private repository.

After a successful run, download the `woowtech-TEST-debug-<source-commit>`
artifact from that run's Actions page. In a public repository the artifact and
its metadata are public; it contains only the APK, checksum and public build
metadata. It is an Actions artifact, not a GitHub Release. The workflow does not
use repository secrets or private fixtures, inject test tokens or Firebase
configuration, or use release signing. The compiler is downloaded from its
public upstream and verified against the checked-in hashes; Gradle caches are
disabled.

The artifact contains the source commit and run information, aapt badging and
permissions, apksigner verification and SHA-256 checksum. Check the checksum
after downloading. The source commit is the PR head (not the synthetic merge
commit) or the push or dispatch commit. Before uploading, CI checks the actual
APK package ID `io.woowtech.agent.dev`, debuggability, test label, INTERNET
permission, absence of Firebase client resources and entry points, and signature
against the runner's debug certificate. The distinct package ID is intended to
allow installation alongside the release app; device installation and behavior
still need testing.
If verification fails, CI uploads only sanitized aapt and public certificate
diagnostics; it does not upload the unverified APK.

This build is intended for native pairing and existing chat tests with the
selected service. Product server settings remain unchanged, and the selected
service may be a production service. Full workspace integration is not yet
connected; workspace availability is not established. Firebase-dependent
features are unavailable because this build has no Firebase configuration.

CI generates a dedicated debug signing key in the runner temporary directory,
passes its explicit path to Gradle, and independently compares the exported
public certificate with the APK signer. The private key is not uploaded.
The key can change between runs.
Do not assume a later artifact can update an earlier test installation or retain
its data. Follow-up: design a separately managed, securely stored test signing
identity if update compatibility across CI runs is needed. Do not reuse the
release key.

## Pinned API 35 smoke

`WOOWTECH pinned APK API35 smoke` downloads artifact `15465917460` from run
`46606154735`, verifies its source `3fbadaa256460210ffba0dea8996df442d3c0d4f`
and APK SHA-256 `9c1afc68dc7f7f4c26c4d53c7589b07cc5a397fbe034223f592006deddd40ff2`,
and installs that exact APK on a disposable API 35 emulator. The workflow is
pinned to this single artifact and will fail if it has expired or disappeared.

Before installation, the smoke job enables airplane mode, disables Wi-Fi and
mobile data, and requires there to be no default network. It installs a blank,
independently signed synthetic debug APK with package `io.woowtech.agent` alongside
the test APK, then checks installation, launch, focused window and process
survival. The evidence contains a screenshot and a concise result. The control
is not the actual official APK, so it checks package-ID coexistence only;
official release coexistence, pairing, chat and workspace are outside its
scope. No pairing codes, live server, or physical device are used.
