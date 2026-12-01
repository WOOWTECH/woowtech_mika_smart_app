# Native store review fixture

This is an isolated candidate, not an enabled workspace integration. The JVM tests use only
synthetic values, a non-cryptographic stand-in for Android Keystore, a local TLS server, and
an Android filesystem stand-in. They do not contact HA or a push provider.

* A legacy `.new` is uncommitted and its history is unknown, even if a base file is also
  present. Reads and writes stop before `AtomicFile.openRead()`; no file is promoted or
  removed. There is no automatic recovery UI or claim that `.new` was committed.
* The write path syncs and closes the staging file, atomically renames it, syncs the parent
  directory, then checks the observed bytes. The public Android `android.system.Os` methods
  used here are available on the app's minSdk 30. Unsupported directory syncing, errors, or
  an unexpected non-directory cause failure; a post-rename error is ambiguous and can leave
  either state visible. Readback only detects some silent failures. Neither it nor successful
  fsync establishes a hardware power-loss guarantee. Android device/filesystem behavior has
  not been tested by this harness.
* The encrypted file remains bounded to 512 KiB. When the old JSON representation would
  overflow, a positional encoding with a single-bit-field representation of lifecycle flags
  gives old near-limit records room for verify and retire. Current code reads both formats;
  an older app cannot read the compact format and fails closed on downgrade. The same limit
  makes it impossible to promise that an arbitrarily full legacy record can acquire a new
  512-byte push environment without freeing capacity; existing records are never discarded.
* The pairing entry point checks the 20-record limit and reserves 192 KiB for a bounded
  exchange plus 2 KiB per record for discovery/lifecycle before calling the server. The
  exchange parser limits the entire response to 64 KiB and the token to 4096 UTF-16 units;
  JSON nesting and escaping, origin and metadata fit the reservation for that contract. The
  resulting actual entry is also checked against the reservation. This is conservative: a
  small response can be rejected when the reserved maximum does not fit. Extra bounds,
  remote rejection, invalid response, encryption, disk space, I/O, and process failure can
  still occur after a one-use code was consumed; no transaction spans server and device.
* A stable private lock file and in-process monitor serialize all cooperating store
  transactions. The fixed staging file is used only while holding the lock; an abandoned
  staging file is preserved and blocks operations pending recovery, never read or promoted.
  Processes or old versions that do not acquire this
  lock can still race. The lock is held during exchange to reserve capacity; the HTTP call
  has a 20-second timeout, and other store operations wait (including any caller on the UI
  thread). Lock acquisition itself has no timeout. Device/process-crash and hostile
  same-UID filesystem behavior are not covered by JVM tests.

To reproduce the prior cross-process lost update with this fixture, save the unmodified
`54284630` `BotNativeStore.kt` to a file on the test volume, then set `NATIVE_STORE_SOURCE`
to that file and `NATIVE_PROCESS_ONLY=1` when running `run-jvm.py`. The two processes both
add a synthetic record; the original implementation leaves just the first record. Add
`NATIVE_BASELINE_NEW=1` to run the separate control showing that the original store treats a
lone `.new` as empty and deletes it on the next save. Unset all three variables to run the
positive and negative regressions against current source. The fixture uses `TMPDIR` and forwards
`java.io.tmpdir` to child JVMs. Set `JAVA_HOME` to the approved JDK 17 and `TMPDIR` to an
owned external-volume directory.
