# Public synthetic signed-profile vectors

These are byte-for-byte copies of the public HA prototype bundle supplied for iOS
integration. They contain synthetic public test keys, never release trust or private
keys. They do not enable a profile endpoint, product handler or workspace capability.

- Source bundle: XZ, 46,812 bytes, SHA-256 `441cd2fc0884543694423d449fba4e5e696e029ad6d6fd26f2dca85dec2e248b`.
- `profile-v2-vectors.json`: 311,233 bytes, SHA-256 `3117637a1884d66496356577358d392ee21559021265278a861744d00bc5bbc7`, 36 portable document vectors.
- `profile-wire-v3-vectors.json`: 440,342 bytes, SHA-256 `8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268`, 76 raw response vectors.
- Contract `frontend/native/fixtures/profile-contract.json`: SHA-256 `5fa6425b27154c007aed254afab70df23635c5def7d0bc1ca0cdcd7681887b56`.
- Schema `frontend/native/fixtures/profile-wire-schema.json`: SHA-256 `3b2a7f3064230f0983135f7d98186865645e5ca5d1495de7d88d8aaf70a23983`.
- Reference `profile-verifier.cjs`: SHA-256 `293e642f4801ec0831207a785fe049adc7ce2b0c5b36cf7bf651badaa16b6132`.
- Reference `profile-json.cjs`: SHA-256 `bbcaa37af71ba2d892576052a32a8c509a3d378ee2eb60db2dafdfddf4c2d044`.

`NativeWorkspaceSignedProfileTests` logs one line per vector. Portable document
objects are serialized by the test; raw `documentBase64` responses are decoded to
bytes and passed unchanged to the verifier. A malformed native input that cannot be
represented by the typed Swift API is explicitly logged as `native-input-rejected`,
not as a verifier rejection. A fixture or test setup failure is never counted as an
expected rejection. These 112 cases are shared reference vectors, not 112 new
product features or independent reference implementations.

The test requires all 76 raw cases to call the actual verifier with decoded raw
bytes. Of the 36 portable cases, 33 must call it; precisely three must reject at the
typed input boundary: unknown mode, null source assets, and non-array scopes. It
also tests explicit null scopes separately, and checks that a null IIFE override
remains null and reaches the verifier instead of reverting to the fixture default.

A passing result tests only the candidate verifier and immutable bootstrap snapshot.
It does not establish real HTTPS, server runtime attestation, deployed release keys,
full workspace, WK execution, product capability negotiation or device acceptance.
