# Signed profile candidate v3

This directory pins HA's public contract at `ac86dc66200029540008f848fa6a7f3216aff51d`. The later inventory-only head is `e4c36dc525aa0fea6c13ce64716aaf5f4f72cba4`; it does not change the profile package. `handoff.json` records the independently checked XZ and all eleven supplied file hashes. Test fixture public keys are not release keys.

The Swift candidate consumes the original response bytes. Neither the outer document nor the signed payload may first pass through a parser that discards duplicate keys. The signature covers the decoded payload bytes exactly. An accepted profile has no advertised operations, `fullWorkspace=false`, and `runtimeAttestation=false`.

The native caller chooses source manifest v1 or classic manifest v2. In classic mode the signed descriptor and actual execution bytes must match, and subsequent injection must use the returned immutable source snapshot. Verification of the three transport modules and IIFE does not authenticate the complete application dependency graph.

## Native admission requirements

The supplied origin, Bearer session verification, connection identity, generation and time must come from native state. The unsigned outer environment must match that native session. A matching change to both environments can still pass signature verification; the release signature does not bind an environment or a server session.

Before returning an internal committed proof, compare the release counter against the maximum of the App's minimum and the latest durable counter for that connection and environment. Recheck the binding/generation after verification, compare concurrent commits against the latest floor, and save the counter and native clock high-water atomically. Failure to obtain trusted time or durable state must refuse a proof. Logout and restart must not reset these values. Persistence tests do not establish protection against an OS backup rollback or storage tampering.

Keys come only from the App's pinned key map. This revision supports a trusted App update introducing approved current/next keys and a new floor; it has no remote rotation metadata. There is no approved production key, signer, authenticated profile endpoint, or native product registration in this candidate.

The internal commit gate is unavailable by default. Its configured form requires a native binding authority, a trusted-clock provider and a serializable transactional store. Verification and the final binding/time check occur inside the transaction; a receipt is returned only after the store succeeds. The provider must reject corrupt or unreadable existing state, preserve counters across logout/restart, and serialize every instance/process using its namespace. A bare Keychain read/update pair is insufficient. No production provider is supplied or wired by this candidate. Tests use synthetic clocks/signatures and a test-only file lock plus atomic file replacement; reopening that file is not evidence of OS rollback protection, crash durability, device Keychain behavior or reboot survival.

The internal receipt is a verification result, not a documentStart admission credential. Any eventual consumer must independently recheck the selected connection, session, document identity, generation and expiry before injecting the immutable source. The profile verifier retains the native 2048-byte origin bound, beyond HA's origin check; the caller also retains existing selected-service address restrictions. These restrictions must not be reported as identical acceptance of every WHATWG origin or as changes to the HA wire contract.

## Evidence boundaries

The 36 artifact vectors and 76 raw vectors are separate sets with overlapping behaviors. Raw vectors supply `documentBase64`; overrides replace defaults, including explicit `null`. Each set has its own public key. A same-implementation Node replay is not Swift evidence. Swift execution results must cite their exact source head and runner log separately from the HA report.

The portable Swift harness distinguishes 33 verifier calls from three native typed-input rejections (unknown execution mode, absent assets, and a string in place of a scope array). All 76 raw cases are intended to enter the byte verifier. Fixture length and SHA-256 checks precede fixture decoding. These describe test construction; they do not establish a passing run.

Earlier WK and TLS evidence remains tied to its original source: Store `ea1d24f4` passed WK21 and the two independent classic CSV/403 fixtures using synthetic HTTP/profile; `907c0540` passed three Swift loopback TLS cases separately. Neither result establishes a WK → signed profile → normal TLS → HA product chain. The earlier custom-scheme module-import failures remain recorded.

HA's workspace inventory scans source text; its 435 API strings are not 435 authorized routes or tested scenarios. Product integration still needs an entry before all `main.tsx` imports, explicit policy for the remaining APIs, DOM media/range behavior, workers/worklets/WebSockets, and the complete executable/resource graph. No fallback to cookie pairing is authorized by this profile.

CryptoKit verifies the exact message data using Apple's [Curve25519 signing public key API](https://developer.apple.com/documentation/cryptokit/curve25519/signing/publickey/isvalidsignature(_:for:)). The fixture's SPKI wrapper must be checked before passing the raw key to [init(rawRepresentation:)](https://developer.apple.com/documentation/cryptokit/curve25519/signing/publickey/init(rawrepresentation:)).
