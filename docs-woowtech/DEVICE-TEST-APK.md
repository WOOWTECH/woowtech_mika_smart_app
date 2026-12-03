# Android website and recovery test APK

The `WOOWTECH website and recovery test APK` workflow builds the WOOWTECH Direct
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
configuration, or use release signing. The step-scoped, read-only GitHub
workflow token authenticates the official public compiler download; the token
is not passed to Gradle or the APK. The compiler is verified against the
checked-in hashes; Gradle caches are disabled.

The artifact contains the source commit and run information, aapt badging and
permissions, apksigner verification and SHA-256 checksum. Check the checksum
after downloading. The source commit is the PR head (not the synthetic merge
commit) or the push or dispatch commit. Before uploading, CI checks the actual
APK package ID `io.woowtech.agent.pocomediaqa`, debuggability, test label, INTERNET
permission, absence of Firebase client resources and entry points, and signature
against the runner's debug certificate. The distinct package ID is intended to
allow installation alongside the release app; device installation and behavior
still need testing. The final `woowtech-TEST-debug` artifact is uploaded only
after the same APK passes synthetic website-entry cancellation and encrypted
store instrumentation, a recovery UI case, a Keystore setup and partial
recovery case, and read-only support cases on API 35 and API 36 GitHub
emulators. Each suite uses a fresh emulator to isolate device state. An
intermediate candidate artifact is not evidence that those checks passed.
These cases do not cover every storage interruption or establish real-device
or production-service compatibility.
If verification fails, CI uploads only sanitized aapt and public certificate
diagnostics; it does not upload the unverified APK.

The product entry accepts a website invitation URL or a website address for
Email login. Cancellation must not create a profile, exchange a native pairing
code, or change existing native credentials. Legacy native chat intents remain
closed; an explicit recovery-only entry retains access to encrypted-store
review. The partial-write case verifies that ambiguous bytes remain intact and
cannot be refreshed into an apparently successful pairing.

Native session/profile transport candidates are not enabled as product workspace
capabilities. Website service compatibility, actual login, hardware permissions
and every mobile tool still require separate validation. Firebase-dependent
features are unavailable because this build has no Firebase configuration.

CI generates a dedicated debug signing key in the runner temporary directory,
passes its explicit path to Gradle, and independently compares the exported
public certificate with the APK signer. The private key is not uploaded.
The key can change between runs.
Do not assume a later artifact can update an earlier test installation or retain
its data. Follow-up: design a separately managed, securely stored test signing
identity if update compatibility across CI runs is needed. Do not reuse the
release key.
