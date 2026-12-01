# Joint release candidate: Android test only

This is an offline cross-language candidate for HA's `20261201-joint-release-contract-1`. It does not install a product key, register a route, persist a release floor, grant workspace capabilities, or prove runtime provenance. The native owner, durable anti-rollback store and revalidation at use remain future work.

The public synthetic contract and original 43 vectors are unchanged under `app/src/androidTest/assets/woowbot/joint-release/`. The delivery archive SHA-256 is `f2577169c094e8185e8730c9b0008e99b00c4da829c6b804d6303f6800423479`. The contract is 7,771 bytes, SHA-256 `4a868ac84563427ced65d4821d498255361502b25807fcab82166728cf545856`; the vectors are 75,940 bytes, SHA-256 `4441bf2f3a3b3fd34da993cba52860a3fb274cef280264de04ed73eeddf2ad22`. Their embedded public key is test trust only.

The test candidate verifies all three Ed25519 signatures using the existing test-only Tink implementation, checks the exact signed byte lengths and hashes, enforces the closed formats and package graph, takes owned snapshots before callbacks, and rechecks native binding, floor, and time after asset reads. A successful result exposes defensive copies and no operation authorization. There are 3 positive and 40 negative fixed cases; the instrumentation checks state changes and snapshot isolation too. The older 76 profile vectors remain unchanged.

`run-jvm.py` is a lightweight preflight: set `TINK_JAR` to the pinned 1.24.0 jar, `JOINT_EXTERNAL_TMP` to an existing external directory, and optionally `JAVA_BIN` and `WORKSPACE_TEST_JARS` as in `tools/native-workspace-test/dependencies.py`. It compiles and runs without Gradle or a device. JVM success is not Android success.

The `joint-release` GitHub job builds the existing test APK, verifies that both fixture files appear only in the test APK, runs each vector on disposable API 35 and 36 emulators, and validates an identified instrumentation/logcat receipt. The CI runner is restricted to GitHub-hosted Linux. No Android result is claimed until that job actually passes.
