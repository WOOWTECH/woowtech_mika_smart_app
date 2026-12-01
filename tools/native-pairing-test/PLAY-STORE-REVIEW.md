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

The key is initialized under the cooperating store lock before an exchange, so fallback
encryption cannot race first creation by another current cooperating exchange. This does
not coordinate old code or external key deletion, and the JVM fixture is not a real
Keystore concurrency test. If recovery-copy creation, writing, close, or sync fails, the
result is unknown even if an empty or partial marker exists; no marker is discarded.

For non-duplicate blocked artifacts, the UI provides a read-only assistance path and
advises against clearing storage or sharing credentials/files. Its optional `NRS-XX` code
is a snapshot of artifact categories only: bits 01 base, 02 staging, 04 `.new`, 08 `.bak`,
10 recovery, 20 reservation, and 40 archive. Listing can fail or change afterward; obtaining
the code can create the stable lock file. This is an escalation aid, not a repair/export
tool or a promise that support can recover data. Unknown exchange results allow an explicit
local-only refresh, then a new invitation; this neither verifies the server nor replays a
request. A user must check the service independently before requesting a fresh invitation.

The pairing/support screen and its unknown-outcome refresh use a non-restoring entry read:
any `.bak` name blocks with recovery status, and the base is opened directly rather than
through `AtomicFile.openRead`, which can restore `.bak` or remove `.new`. A lone backup is
preserved and can be reported as `NRS-08`; no filename, connection or credential is shown.
Ordinary `all()` and other legacy callers retain their prior lone-backup restoration behavior.
The entry read cannot prevent old versions, arbitrary same-UID code, or independent existing
push/background reads from restoring a backup separately; no global freeze is claimed.

Current cooperating processes use a separate stable `woowbot-native-publication.lock` to
order recovery-marker creation against the final success check of a write or duplicate-stage
archive. The publication lock is never held while acquiring the store lock or while writing
the recovery body. A marker published first prevents a later successful final check; a final
check completed first orders that write before a later marker, even if calls overlap in time.
Publication before fallback encryption leaves an empty blocker if encryption fails, and a
short or unreadable recovery body is reported unknown and retained. If the publication lock
cannot be acquired within 200 ms, a committed write is unknown and fallback may be unable to
create even a marker; do not claim the exchanged credential was saved. The lock file must not
be removed or replaced while current processes are running. Old or arbitrary same-UID code
does not cooperate, and this protocol cannot guarantee physical durability after power loss.

The Play store now uses an existing-key-only cipher and prepares its key while holding the
cooperating store lock, before a one-shot exchange. Creation is refused when any base, side
file, archived duplicate, or reservation could depend on a missing key; an existing but
unreadable or non-secret alias is never replaced. A successful preparation tests encrypt
and decrypt. Loss after the exchange produces an unknown outcome and attempts to retain a
recovery blocker, without regenerating a key or replaying the exchange. A stale reservation
can also block new key creation until explicitly resolved; that is a conservative consequence.
The Android Keystore may lose a key permanently, and old or arbitrary same-UID code and
external alias deletion do not follow this lock; no automatic repair is implied.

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
`NATIVE_KEY_ONLY=1` selects the missing-key fixtures and can be combined with
`NATIVE_RECOVERY_CRYPTO=1` to test ciphertext preservation. `run-keycipher-jvm.py` compiles
the actual Play store and shared `KeyCipher.kt` together against an in-memory synthetic JCA
provider and filesystem stubs; neither test substitutes for testing key deletion, alias
states or concurrency in Android Keystore.
The separate synthetic Keystore workflow runs API 35 and 36 on fresh disposable emulators.
Each case creates a random test-only alias and isolated directory, encrypts a fixture in the
old Play JSON/AES-GCM format, verifies it is readable, then deletes only that case's alias.
Cases check missing-key behavior before and after the one-shot exchange and report each
result without uploading raw emulator logs or screenshots. The fixture is not an APK upgrade
from the old Play build; the tests do not cover actual servers, physical hardware, key loss
caused by reboot or operating-system policy, cross-package ciphertext, or production data.
An earlier integration run, https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46684699563,
failed `BotNativeRecoveryDeviceTest#screenLockCancellationRecreationAndAuthenticatedArchive`
while both store device tests passed. Its sanitized log reports `java.lang.AssertionError`
at `BotNativeRecoveryDeviceTest.kt:94`, wrapping the `ComposeTimeoutException` at line 50
while waiting at line 83 for archive-complete UI after PIN input. It did not expose the
underlying state or cause. A later successful run does not explain or
erase it. Subsequent failures emit only whitelisted test names, result categories, exception
types, source locations, fixed phase labels and selected boolean states to job log and summary;
the diagnostics can still be unavailable if instrumentation never produced them.
Run https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46688316436 failed the
recovery test while waiting for cancellation feedback and failed the unknown-outcome test
while waiting for its initial confirmation; both StoreDevice tests passed. The recovery
test could mistake the app's editable pairing fields for the system credential prompt. A
failed recovery also leaves synthetic staging that can block the next test. These are
plausible test-interference causes, not proven explanations for either run. Later CI runs
use isolated disposable emulators for the two UI tests and wait for a system credential
window before sending input, retaining failure outcomes and sanitized diagnostics.
