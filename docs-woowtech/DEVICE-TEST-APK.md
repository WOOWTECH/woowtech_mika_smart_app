# Offline Android test APK

The `WOOWTECH offline test APK` workflow builds the WOOWTECH Direct debug
variant with `-PdevInstall` on a GitHub-hosted runner. It accepts same-repository
pull requests and pushes to its named branch. Manual dispatch becomes available
when the workflow exists on the repository's default branch; select the desired
branch when dispatching it. Private repositories and fork PRs are rejected,
so the uploaded source-derived artifact cannot come from a private repository.

After a successful run, download the `woowtech-TEST-debug-<source-commit>`
artifact from that run's Actions page. In a public repository the artifact and
its metadata are public; it contains only the APK, checksum and public build
metadata. It is an Actions artifact, not a GitHub Release. The workflow does not
use repository secrets or private fixtures, supply Firebase configuration, or
use release signing. The compiler is downloaded from its public upstream and
verified against the checked-in hashes; Gradle caches are disabled.

The artifact contains the source commit and run information, aapt badging and
permissions, apksigner verification and SHA-256 checksum. Check the checksum
after downloading. The source commit is the PR head (not the synthetic merge
commit) or the push or dispatch commit. Before uploading, CI checks the actual
APK package ID `io.woowtech.agent.dev`, debuggability, test label, lack of
INTERNET permission and Firebase client resources, and signature against the
runner's debug certificate. The distinct package ID is intended to allow
installation alongside the release app; device installation and behavior still
need testing.

The APK is **offline**: service pairing, network-backed features, Firebase and
workspace access cannot be tested with it. It has no INTERNET permission, so
its own processes cannot connect to production or test servers. An external
browser or other app opened by the user is outside this restriction and can
still access the network. The bundled relay portal shortcut is removed and its
default address points to `test.invalid` in this test build. Workspace availability is not established by this
build.

The debug signing key is generated on the runner and can change between runs.
Do not assume a later artifact can update an earlier test installation or retain
its data. Follow-up: design a separately managed, securely stored test signing
identity if update compatibility across CI runs is needed. Do not reuse the
release key.
