# Native store candidate: reservations, compatibility, and uncertain outcomes

## Direct store risk follow-up

The Direct dry-run at commit `6df93d5859dffc2fe7515687776d878731b8e69b`,
https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46691467852,
passed five cells and failed API 36 recovery while waiting for an editable active window
at `BotNativeRecoveryDeviceTest.kt:65` (called from line 73). The original run is retained.
It did not record enough window or activity state to establish whether the prompt appeared.
The follow-up narrows selection to editable system credential windows and also checks
interactive windows if focus is on the keyboard. It sends a second Back only while a system
credential input remains visible. It adds sanitized boolean/phase diagnostics and keeps the
archive, cancellation, and no-data-loss assertions; a subsequent pass does not prove the
original failure cause or exclude product lifecycle issues.

The current follow-up initializes the existing alias under the cooperating store lock before
redeeming a code, and probes an encrypt/decrypt round trip before the network call. Store
reads, writes and lock-free fallback encryption never create a missing key. Creation is
refused if the base, side files, recovery copies, archives or reservations exist. This does not
coordinate older versions or arbitrary same-UID code and cannot prevent external key loss.

Before encrypting an unconfirmed response the fallback publishes an empty recovery marker
under a separate stable, cross-process publication lock. A writer takes this lock for its
last recovery check: a published marker prevents a success result. A marker published after
that check is ordered after the successful commit, and later reads fail closed. Publication
lock timeout, encryption, write, close, sync or bounded readback failure reports unknown;
an incomplete marker is retained, not described as a successfully saved response. Failure
to publish at all or a process crash before the response is preserved can still lose a
consumed code. A crash after marker publication but before complete ciphertext leaves a
possibly empty or partial file; the on-restart recovery UI cannot prove preservation.
There is still no general in-app recovery for conflicting copies or stale reservations.

This isolated candidate is not a workspace integration. JVM fixtures use synthetic data,
a non-cryptographic Keystore stand-in by default, and loopback TLS only. A separate AES-GCM
fixture uses a fixed synthetic key and is not Android Keystore. Harness output is captured
in memory and restricted to statuses, test names, and source locations; fixture values are
not printed or written to logs. Test files and subprocess temporary paths use `TMPDIR`.

* Transactions use a stable private file lock plus an in-process lock with a 200 ms
  acquisition deadline. A stalled network exchange holds neither lock. Filesystem operations
  within an acquired transaction, including fsync, have no deadline; an actual stuck I/O
  operation can still block its calling thread. Locks coordinate only versions and processes
  that use them, not an older installed version or arbitrary same-UID code.
* A pairing reserves the 20-record limit and worst-case capacity under that lock. The marker
  contains only a random filename and elapsed-realtime timestamp, never a credential. It
  expires after 45 seconds and is cleaned on a later reservation or add; a process crash
  therefore does not leave an indefinite reservation. Reboot or clock rollback invalidates
  timestamps in the future. Other changes must respect live reservations. A late exchange
  response cannot consume an expired slot. The one-shot HTTP call has a 20-second timeout.
* After receiving a response that cannot be confirmed, including an expired reservation,
  a staging failure, or an ambiguous rename or post-rename failure, the store attempts to
  keep an encrypted, unconfirmed recovery copy. This may duplicate an already-committed
  response and is not proof that either copy is active. The recovery filename is created
  exclusively and directory sync is attempted before writing; if that sync fails, the store
  still attempts the write and another directory sync. A partial or complete copy is preserved
  even if a later write or sync fails. A failure before such a copy can be
  created (e.g. encryption, lock, or disk failure) can still lose an already-consumed code.
  If no copy can be created after an ambiguous commit, the result remains unknown. A crash
  between redemption and preservation, or during creation or writing, may still lose the
  response. No server/device transaction or automatic replay exists. Recovery copies are
  created without acquiring the store transaction lock so a busy lock does not itself
  prevent preservation; a concurrent operation already past its recovery check can finish
  while a copy is being created. Subsequent operations detect it and fail closed.
* `.new`, `.staging`, and recovery copies are unconfirmed; reads and writes fail closed when
  they are present. A failed staging write, close, fsync, or pre-rename move retains the copy,
  including a possibly partial copy. The candidate UI offers a strictly limited review: only
  when `.staging` and the valid base both authenticate and their decrypted bytes are identical,
  with no other
  unconfirmed copy, backup, or reservation, can a user confirm and pass a fresh Android device
  credential challenge to archive the duplicate. The encrypted base is never replaced and
  the archived duplicate is not deleted. The user is warned existing connections may resume.
  File identity, both ciphertext digests, blockers, and the 64-archive bound are rechecked under the cooperating
  store lock after authentication; devices without stable file identities fail closed.
  Any reservation marker, including a stale one left by a crash, blocks this narrow review;
  this workflow does not remove or expire reservations while the store is blocked.
  Empty, partial, different, undecipherable, oversized, or otherwise ambiguous copies still
  require assistance. There is no general conflict resolution or credential recovery workflow.
  Archives are retained in no-backup app-private storage with no automatic deletion.
  The device credential callback gates the UI action but is not a Keystore cryptographic
  authorization token. Activity destruction cancels a pending prompt; an authentication
  callback is not explicitly gated on the host being resumed, so background/lifecycle behavior
  still requires platform validation. A post-archive read failure is reported as an unknown
  outcome; the encrypted base and archived copy are not automatically replaced or deleted.
  Staging uses exclusive creation and syncs the directory before writing, so an interruption
  after that sync can leave even an empty marker. This is not a guarantee against hardware or
  filesystem loss, or a crash before that sync. If staging failed after redemption, the stage
  can be empty or partial; the additional recovery copy is best effort and can itself fail.
  Archiving creates and syncs a unique private directory, atomically moves the duplicate into
  it, then syncs both directories. Failures after the move are reported as unknown, and a
  newly appearing recovery copy keeps subsequent reads blocked. Power loss can still leave
  an uncertain directory state; the candidate never substitutes the archive for the base.
* A lone legacy `.bak` is restored for compatibility. When both `.bak` and the base exist,
  both are preserved and access requires recovery: Android's automatic restore could replace
  the base. Commit readback uses the base directly and preserves late `.new` or `.bak` files.
  Older versions do not honor the new staging/recovery checks or cross-process lock, so a
  downgrade or concurrent old process can still overwrite or discard unconfirmed copies.
* After rename, parent-directory fsync failure or readback failure means the change may
  already be visible. For redeemed responses, a retained recovery copy produces a recovery
  notice; other changes, or a failure to create that copy, report an unknown outcome. UI code
  presents these states and triggers a native-change refresh. A failure to persist a
  separate outcome marker means this notice does not necessarily survive activity/process
  restart. Readback and successful fsync are not proof against power failure or hardware loss.
  Android filesystem and UI behavior have not been tested on a device in this fixture.
* New writes use the legacy JSON object format only. The store can read compact records from
  the prior isolated `fa54` candidate, but it cannot make an already-full compact record
  readable by old versions without extra space or data loss. Legacy ciphertext remains
  bounded to 512 KiB. For an already-full legacy record, verify, retire, or push-environment
  pinning may exceed the limit: the operation fails, the original file remains untouched,
  and no claim is made that retirement succeeded. Fresh pairing reserves 192 KiB plus 2 KiB
  per connection for lifecycle/push fields, so a small response may be conservatively denied.
* `compatibility.py` compiles the actual `54284630` store and this candidate in separate JVMs,
  exercises old → new → old reads, demonstrates that the old reader ignores an unconfirmed
  stage which the candidate blocks, tests the old reader after duplicate archiving, and tests
  the unchanged full legacy file. Older versions ignore the archive and do not honor the
  candidate's staging/recovery checks; this remains unsafe as a downgrade while interrupted
  artifacts are present. Setting
  `NATIVE_COMPAT_SOURCE` to a copy of the `fa54` store and `NATIVE_COMPAT_NEGATIVE=1`
  demonstrates the prior compact format being rejected by the actual old reader.
* `CrashStoreTest` uses synthetic data and child-process termination at stage creation,
  partial write, completed file sync, rename, and recovery-copy creation and partial write.
  It also exercises both ambiguous rename outcomes, failed recovery encryption, legacy backup
  coexistence, and readback side files. These are JVM stand-ins, not a power-cut test or
  Android Keystore/filesystem validation.
* `RecoveryWorkflowTest` covers stale reviews, conflicting files, bounded archive failures,
  cross-thread and cross-process races, and child-process death during archiving.
  `RecoveryAuthenticationTest` checks callback cancellation and one-shot behavior using JVM
  framework stubs; it does not establish platform authentication behavior on an Android device.
  `NATIVE_RECOVERY_CRYPTO=1` exercises matching and tampered ciphertext using the actual store
  with the synthetic JVM AES-GCM stand-in.
* `BotNativeRecoveryDeviceTest` is restricted to a disposable emulator with an initially
  empty native store and no screen lock. It creates only a synthetic connection and PIN,
  exercises review, activity recreation, rejected authentication, and a credential-confirmed
  archive with Android Keystore. The dedicated candidate workflow runs it without uploading
  emulator logs or screenshots. This is not a real-device, power-cut, or downgrade test.

Set the approved `JAVA_HOME` and an owned external-volume `TMPDIR` before running the tools.

`NATIVE_COMPAT_OLD_SOURCE` can select an explicit old store source for the same
synthetic cross-process fixture. The Play candidate's `app/src/woowtech/.../BotNativeStore.kt`
at commit `6988f6685be40595a200013d7a03011bf35baaf8` (SHA-256
`1f35e63b414231049f1c24882c9257ca5ca95a26798cb9e7ba4e41983e208b9e`) passed
the ordinary old/new/old and full-file phases against this Direct candidate.
The cipher and Android filesystem are JVM stand-ins; this does not establish
Play application integration, Android Keystore compatibility, crash durability,
or safe recovery of conflicting copies.
