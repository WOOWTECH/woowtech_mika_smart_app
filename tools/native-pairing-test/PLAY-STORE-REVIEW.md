# Play native store candidate

This isolated candidate starts at `beb55c12dc9abd93e7b74705081521dfd35a263f`.
The old side of `compatibility.py` is the actual Play woowtech source from that commit,
verified against SHA-256 `1f35e63b414231049f1c24882c9257ca5ca95a26798cb9e7ba4e41983e208b9e`.
The new side is the Play woowtech source in this checkout. The two JVMs use synthetic
fixtures and a cipher/Android filesystem stand-in; this does not test Android Keystore,
cross-package ciphertext portability, a real user or power loss.

Play keeps its existing JSON fields, pairing response interpretation, push environment
pinning, application IDs and source sets. No Firebase or push implementation is changed.
The exchange body is now explicitly one-shot and has a 20-second total timeout: the old
Play implementation can otherwise replay a POST after HTTP 503 `Retry-After: 0`, even
with connection retries disabled. Failures that may have consumed a code are surfaced as
uncertain rather than inviting an automatic retry. A 45-second reservation covers the
20-record limit and bounded storage capacity without holding the lock over the network.
Very large existing records or future updates may still fail safely at the 512 KiB limit.

Direct's separate environment provenance and compact-record features are not ported:
Play's current `BotPairingSession` does not carry those semantics. A Play push discovery
pin retains the old exact-record comparison and permitted values; ordinary push transport
already validates the discovered ID before pinning. A full file may prevent an update.

`.staging`, `.new`, recovery copies, and coexisting base/legacy backup files block store
access. A lone legacy backup may be restored. Only authenticated, byte-for-byte identical
decrypted base and staging data with no other blocker are eligible for explicit user review
and a fresh screen-lock challenge. The duplicate is archived encrypted; the base is not
replaced. Review is revalidated under the cooperating process lock. A stale reservation
also blocks recovery, as do missing stable file identities and the archive count bound.
All other interrupted or conflicting copies require assistance. Directory fsync, file sync
and readback reduce uncertainty but cannot prove durability after hardware or power loss.
There remain windows between code redemption and successful recovery-copy creation.

Old Play versions ignore the new staging, recovery, reservation and lock protocol and may
change the base or remove an AtomicFile side file. Downgrade or an old concurrent process
is unsafe while any unconfirmed artifact exists. The compatibility test intentionally
shows that the old reader ignores a synthetic stage while the new reader blocks it.
The store lock does not coordinate older or arbitrary same-UID code; emergency recovery
copy creation also occurs outside that lock so that lock contention does not prevent it.

The framework device-credential prompt gates the UI action, but does not bind an Android
Keystore cryptographic authorization token. Activity destruction cancels its pending
callback; the callback is not explicitly gated on the host being resumed. Android Keystore
and the visible user workflow require the separate disposable-emulator test. No test uses
a real phone, server, Firebase configuration, production connection or HA.

Set the approved JDK, an external `TMPDIR`, and `WORKSPACE_TEST_JARS` to a pinned dependency
directory. `NATIVE_PLAY_BASELINE=1` runs the old-compatible behavior tests; the normal JVM
run includes capacity, interprocess concurrency and forced child-process interruption.
`NATIVE_RECOVERY_CRYPTO=1` uses a fixed synthetic AES-GCM key. The dedicated GitHub workflow
builds both Play debug flavors, runs native push/retirement unit tests, and runs synthetic
API 35 Keystore and recovery UI tests; it does not upload emulator logs or screenshots.
