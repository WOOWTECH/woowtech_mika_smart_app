# Native signed profile: offline candidate

HA revision `ac86dc66200029540008f848fa6a7f3216aff51d`, contract
`20261201-signed-profile-prototype-3`. Bundle XZ SHA-256
`441cd2fc0884543694423d449fba4e5e696e029ad6d6fd26f2dca85dec2e248b`.
All 11 bundle entries were checked by length and SHA-256 before copying the
two public fixture files. Fixture keys are test-only.

The candidate accepts bounded raw document bytes, checks decoded duplicate
keys before mapping, enforces closed schemas and exact bytes for Ed25519,
verifies source and execution asset hashes, and returns no capabilities.
`BotProfileCommit` defines the caller's generation, counter and trusted-clock
transaction boundary; its storage interface is deliberately unimplemented.
The JVM fixture uses a synthetic store. There is no durable counter, trusted
clock rollback implementation, release public key, server endpoint, production
WebView registration, profile fetch, runtime attestation, or full UI asset graph.

Before activation a real no-backup durable store must atomically persist and
recheck both monotonic counter and time under the same lock as service and
generation changes. Concurrent processes need a shared lock. The initial JCA
public-key import failed on API 35/36: Android selected the Keystore factory,
which does not import this SPKI. The candidate now uses Google Tink Android
1.24.0 and requires canonical RFC 8410 SPKI. Crypto failures reject the
profile; Android execution and API 30 support must be independently tested.
Normal authenticated TLS session verification remains the source of the
unsigned environment identity.

Offline Kotlin 2.1.20 / Java 17 tests: all 76 raw-byte vectors and all 36
classic/source vectors matched their expected outcomes, plus a synthetic
generation/counter race check. Both variants compiled the initial candidate
against Android 36 SDK; the initial JCA device test failed on API 35 and 36.
The Tink replacement has not yet been executed on an Android device.
