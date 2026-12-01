# Native store candidate: reservations, compatibility, and uncertain outcomes

This isolated candidate is not a workspace integration. JVM fixtures use synthetic data,
a non-cryptographic Keystore stand-in, and loopback TLS only. Harness output is captured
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
  including a possibly partial copy. Nothing here automatically promotes, overwrites, deletes,
  or treats those files as a committed identity. **There is currently no product recovery or
  review workflow**; the candidate UI explicitly says that assistance is required, and the
  data must be preserved for a future authenticated, bounded recovery design.
  Staging uses exclusive creation and syncs the directory before writing, so an interruption
  after that sync can leave even an empty marker. This is not a guarantee against hardware or
  filesystem loss, or a crash before that sync. If staging failed after redemption, the stage
  can be empty or partial; the additional recovery copy is best effort and can itself fail.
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
  exercises old → new → old reads, and tests the unchanged full legacy file. Setting
  `NATIVE_COMPAT_SOURCE` to a copy of the `fa54` store and `NATIVE_COMPAT_NEGATIVE=1`
  demonstrates the prior compact format being rejected by the actual old reader.
* `CrashStoreTest` uses synthetic data and child-process termination at stage creation,
  partial write, completed file sync, rename, and recovery-copy creation and partial write.
  It also exercises both ambiguous rename outcomes, failed recovery encryption, legacy backup
  coexistence, and readback side files. These are JVM stand-ins, not a power-cut test or
  Android Keystore/filesystem validation.

Set the approved `JAVA_HOME` and an owned external-volume `TMPDIR` before running the tools.
