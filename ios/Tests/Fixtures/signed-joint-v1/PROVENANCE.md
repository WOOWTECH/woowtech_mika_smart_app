# Joint artifact verifier candidate

Copied byte for byte on 2026-12-01 from the owner-provided, independently
hash-verified public HA package at
`/private/tmp/ios-ha-joint-endpoint-1201/source`. No endpoint was contacted.
The native candidate is based on git commit
`f14509fc4bc86bcc04aed32f4cad7f0f790f9b8b` and reuses that revision's strict
`NativeWorkspaceProfileJSON` parser and `NativeWorkspaceSignedProfile` verifier.

| Copied file | Source relative path | Bytes | SHA-256 |
| --- | --- | ---: | --- |
| joint-vectors.json | joint-vectors.json | 75940 | `4441bf2f3a3b3fd34da993cba52860a3fb274cef280264de04ed73eeddf2ad22` |
| joint-contract.json | native/release/joint-contract.json | 7771 | `4a868ac84563427ced65d4821d498255361502b25807fcab82166728cf545856` |
| joint-profile.cjs | native/release/joint-profile.cjs | 9826 | `b2b344d1ab3475a739ec73d4198ce2a4b3d994d34e0fb7fb080f3e3a88053098` |
| package.cjs | native/release/package.cjs | 9766 | `094b93201ef5a7e8d00c6c361178e3634595e2813bf29bbe5c63ed0b66eceaa4` |

The JavaScript files are review references, not runnable fixture dependencies.
The fixture revision is `20261201-joint-release-v1-vectors-1`: exactly 43 cases,
3 expected acceptances with no capabilities and 40 expected rejections. Its sole
public key is synthetic test trust. No private key is included or provisioned.
The new XCTest loader checks byte count and hash before loading the vectors;
setup failures cannot satisfy negative cases. All 43 call the native verifier.

Additional authored tests cover distinct signing key IDs, individually absent
trust pins, independently resealed inner counter/expiry/bundle disagreements,
raw package and manifest binding versus legacy wrapper reserialization,
binding changes during asset reads, Unicode byte identity, scope ordering and
duplicates, both floor directions, clock rollback and exact expiry, callback
ordering/errors, actual input lengths, source-mode extra classic bytes,
foreign-memory snapshot ownership, copy-returning accessors, and signed package
path/graph/file-count/size violations, including valid zero-byte files.
Ephemeral test signers exist only in the new test source and write no keys.

This implementation lane did **not** compile, typecheck, execute XCTest, or run
the JavaScript references. Source inspection and fixture hashing are not passing
test evidence. Existing Package.swift and Xcode configuration were not changed;
the new files use the existing AssistantPersistence source/test directories and
the existing source-relative fixture lookup convention.

The integrating lane subsequently compiled and executed all 16 new XCTest
methods at `9e5559abc5ae951c765a2b6afcdf3b47a956bb29` on macOS/Xcode 27/Swift 6.4:
16 passed, zero failed, exit 0. The exact 43 public vectors all entered the Swift
verifier with the expected 3 accepted/40 rejected outcomes. Evidence is
`coordination/evidence/ios-workspace-core-20261201-212846/result.json`.
This is offline Swift evidence, not iOS WebKit, network or product admission.

## Native dependency and contract boundaries

- The caller must supply one approved Ed25519 SPKI pin map, independently selected
  expected server bundle SHA-256 and bootstrap mode, and synchronous native
  binding/floor/time providers. None is obtained from renderer or response trust.
  There are no production providers or keys in this candidate.
- Binding must provide active, selected, session ID, generation, authorization
  revision, session expiry, kind, via, unique client/admin scopes, canonical HTTPS
  origin and environment ID. Generation must not be reused; revision must advance
  on same-ID authorization changes. Provider coherence/serialization is a native
  owner responsibility. Time is sampled after floor and binding at both ends.
- A bounded native asset reader is still required. It receives each authenticated
  manifest path and exact maximum byte count. Returned bytes are bounded again,
  copied and checked for exact length and SHA-256. For filesystem acquisition,
  the adapter must refuse symlinks at every path component, reject non-regular
  files and bound reads before allocation. This verifier does not implement the
  Linux-specific directory-descriptor reader in package.cjs or invent an iOS one.
- All supplied artifact buffers and trust pins are detached before any callback;
  each asset result is detached before the next callback. Swift Data cannot
  establish whether arbitrary foreign memory is concurrently writable. The owner
  must exclude external mutation during copies; the candidate makes no claim to
  detect arbitrary shared memory. Accessors return further detached copies.
- Canonical origin validation reuses the legacy native implementation, including
  its 2048-byte origin ceiling. Raw JSON keys, signed identifiers and trust-key
  matching use UTF-8 bytes, not Swift canonical Unicode equivalence. All counters
  and times are UInt64 native inputs with the JSON safe-integer ceiling enforced.
- The package reference requires exact presence but specifies no additional
  semantics for purpose, dependencyInventorySource or sourceOverlays. The native
  candidate preserves that behavior instead of inventing validation rules.
  Recorded build evidence and dependency graphs do not prove provenance or
  runtime graph completeness.
- The result is immutable artifact metadata and owned bytes, with fullWorkspace,
  productEnabled, runtimeAttestation and reusableSessionAuthorization false and
  operations empty. There is no floor persistence, admission receipt, production
  store integration, runtime activation, handler registration or use-time proof.
  A serialized native owner with durable floor commit and subsequent binding,
  floor, time and dispatch revalidation remains a separate required dependency.
