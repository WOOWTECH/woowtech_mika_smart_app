# Native Bot audio attachment streaming candidate

Base: integration candidate 58ef7a39. This is a local candidate; no release or device validation is implied.

A 120-second 44.1 kHz, stereo, 16-bit PCM WAV needs 21,168,044 bytes including a 44-byte header, exceeding the previous 8 MiB transport and playback limits. A 48 kHz equivalent needs 23,040,044 bytes. Larger formats can still exceed the new limit.

The explicitly requested audio path accepts at most 64 MiB, checks the response status, final URL, declared and received lengths, MIME allowlist and a minimal file signature, and buffers at most 64 KiB in app code while writing to a private temporary directory. The file is created with 0600 permissions and iOS complete file protection is explicitly set before writing. On physical iOS the code reads it back and refuses the operation unless complete protection is confirmed. The simulator used for initial tests omitted the protection attribute, so its behavior cannot establish physical-device protection. Its type and extension are selected locally, not from the server filename. Redirects remain refused and the existing message-scoped authenticated request is retained. Non-audio sharing retains the 8 MiB in-memory path.

A file owner retains the temporary file while the player or share sheet uses it. On normal completion, cancellation, request failure, or release, the owner attempts to remove its directory. Abrupt process termination or filesystem removal failure can leave protected temporary files until iOS removes them; deletion failure and next-launch scavenging are not yet surfaced or tested. This is not a secure-erasure guarantee. Minimal signatures do not establish that an audio file is valid, safe to decode or playable; AVFoundation performs decoding. Decoder memory usage and real-device sharing remain unmeasured.

Tests cover a 120-second generated PCM WAV, MIME and byte bounds, truncated responses and cancellation cleanup, using an intercepted request and no real service. A simulator result does not establish physical-device file protection behavior, actual playback or another app's receipt of a shared file.
