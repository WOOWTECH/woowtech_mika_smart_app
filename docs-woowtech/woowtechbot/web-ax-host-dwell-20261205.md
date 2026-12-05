# API35 predecessor host dwell diagnostic

This is a test-only candidate based on `62616a5855e1ec078be78e3edfbc1fd79f0a5681`.
It does not change product code, the original process-lifetime/query-history classes,
the Java host, reader, HTML asset, original parsers, or their historical results.
No device result is claimed by this document.

## Question and scope

The stock124 cbe warm target failed while reset passed. In8944 both target methods
passed, but traverse still observed an empty predecessor subtree; that experiment
also changed the DOM/native observation route and kept each predecessor alive9s.
Its original cleanup failure invalidated the complete comparison. In626 the cleanup
repair worked for traverse, but its first snapshot reply timed out before target;
that is an initialization failure, not a target or product result. This candidate
does not use the query-history snapshot ResultReceiver protocol.

Both new arms use the original cbe warm AX/native TextView probe route from loading
through readiness. Eleven fresh, no-input Activities are closed with the original
nonce/instance/request-bound destroy ACK. Host PID/process token stay unchanged,
reader PID/service lifetime/generation stay unchanged, and all12 saved states must
be null. This is not a replay of eleven actual product methods or a fixed failing
ordinal. These controls use the original plain WebView Activity, not the Compose
product host.

The only scheduled intervention is predecessor ready-to-close dwell:

| Arm | Predecessors1–11 after first native/DOM-ready observation |
| --- | --- |
| `immediate` | Close immediately (record actual elapsed) |
| `dwell9000` | Sleep9000ms, with no additional AX or DOM query, then close |

The existing Java host's150ms background JS sampling and change-only native probe
updates continue in both arms. The9s arm permits more of those existing callbacks
and renderer/process work; this is a host-turnover comparison, not a pure clock,
leaf-cache, AX-notification, or product-fix proof. No dynamic clock or sequence is
written to the visible native probe. Android client IPC is not a hard wall-clock
bound; slow/truncated/unknown observations cannot establish an eligible comparison.

Both arms retain the2s/20-poll live-binder boundary after host11. Target12 retains
its original35s readiness window, at most one ACTION_CLICK,8s DOM focus observation,
and original empty-input/event/submit/button assertions. There is no timeout or
action retry, DOM mutation, requestFocus, cache clear, reload, provider install,
process reset or whole-package force-stop during the method. Runner force-stop is
cleanup only.

## Interface

- Class/method: `com.wangzan101.mika.woowbot.BotWebHostDwellDeviceTest#textareaActionClickAfterElevenHosts`
- Args: `enableReaderLikeService=true`, `enableWebViewHostDwell=true`,
  `hostDwellArm=immediate|dwell9000`.
- Gates: DEBUG, WOOWTECHBOT, exact QA/test package, exact method, API35,
  ranchu/goldfish, DONT_SUPPRESS accessibility services; runner additionally requires
  GITHUB_ACTIONS, emulator-5554/qemu, stock `com.android.webview/124.0.6367.219`.
- Runner: `python3 .github/scripts/web-ax-host-dwell.py <apk-dir> <arm>`.
- Status2 key: `webview_host_dwell`, schema1,128KiB cap.
- New workflow: `.github/workflows/web-ax-host-dwell.yml`; exact branch
  `codex/android-ax-host-dwell-1205` or manual dispatch. One build, two fresh default
  API35 AVDs, one method each, fail-fast false. This work did not push or dispatch it.
- Raw/receipt: `web-ax-host-dwell-instrument.txt` and
  `web-ax-host-dwell-receipt.json`, uploaded separately per arm/source.

Each cycle keeps original identity/ready/cleanup data plus start/end/elapsed,
pollCount, and per-phase `observations` for ready/beforeAction/afterAction as reached.
Each phase records original deadline, actual elapsed, attempted/completed polls,
incomplete/loading counts, conditionMet, and `missingPolls` with bounded first/last
full synthetic snapshots. A missing observation means a complete same-window,
reader-visible, native/DOM-ready tree with zero editable AND button nodes; it does
not presume cached-leaf causality. Transient loading/incomplete samples are separately
counted. A cap is512 poll attempts per host; no extra samples are taken to fill a
receipt. The last readiness sample for every host is retained whether it has controls
or not. Per-host missing snapshots are not reduced to the target outcome.

Predecessors also record `dwell.requestedMs/startMs/endMs/actualMs/pollsBefore/pollsAfter`;
counts must be unchanged across dwell. The target cannot have a dwell record.
Both methods must preserve all12 complete cleanup ACKs and reader/settings identity.
Missing phase/identity, late/unsettled/duplicate status2, malformed types, truncated
or foreign-window observations, incorrect dwell/query accounting and incomplete
cleanup invalidate the comparison. Original target failures are retained in raw
JUnit and `targetStatus`; complete failed observations can be eligible, with
`targetPassed=false`. They still cause a failing runner/job. An infrastructure or
fixture initialization failure is ineligible and cannot be relabelled a target pass.

## Source, APK, provider and cleanup binding

The build artifact contains `host-dwell-build-source.json` with source SHA, run ID,
attempt, exact QA/test APK sizes and SHA256. Before installation, runner verifies
that manifest against checked-out GITHUB_SHA/current run+attempt, both APK hashes
and aapt package names. Both arms consume the same named artifact. The new workflow retains the existing
complete-cache offline path and uses the verified3b95 seed-only
`--refresh-dependencies --info` resolution path, with unchanged repositories/pins
and the existing bounded429 wrapper. A carried build
from an earlier run attempt is rejected rather than silently mixed.

The runner reuses626's exact bounded cleanup function: stop QA+test, require known
ps and both filtered `dumpsys activity processes` formats with no live package or
active instrumentation, then independently restore/read back the exact prior two
accessibility settings. Unknown stop state prevents settings restoration and marks
cleanup invalid. Bounded raw stop observations survive failure. No secret/compiler
repository or APK is put in the diagnostic result artifact.

Offline APIs in `web-ax-host-dwell-results.py`:

- `audit(raw, arm)` binds the exact active method/status2/terminal and distinguishes
  original JUnit failure from incomplete evidence.
- `audit_receipt(receipt, raw, arm, source)` replays raw and checks source/hash/APKs,
  build manifest, fixed provider, environment and runner cleanup.
- `compare_receipts(immediate, immediateRaw, dwell, dwellRaw, source)` additionally
  requires same build/APK pair, fingerprint, provider, fixture and settings hash.
  Reader identity is stable within each fresh AVD; cross-AVD PIDs are not compared.

## Local validation and limits

- New offline suite:27 tests, including complete target failures, per-host missing
  observations, dwell/query accounting, window/process/reader changes, missing ACKs,
  source/run/attempt/APK/hash mismatches, malformed framing and pass relabelling.
- Existing query-history/cleanup suite27 and process-lifetime suite17 passed.
- SDK36 javac and Kotlin2.1.20 signature compilation: exit0, real AndroidX/JUnit,
  generated BuildConfig boolean stub only. This is not an APK/Gradle/OS build.
- Python AST, workflow YAML/embedded Python, shell syntax and git whitespace checks
  are recorded alongside file hashes in local evidence.
- Evidence: `ax-host-dwell-sdk-check-20261205.json` and
  `ax-host-dwell-local-check-20261205.json` under the existing
  `evidence/poco-share-input-20261203` root.

No local emulator/device/Gradle/native runner was used. Dynamic interpretation waits
for both fixed arms and full cleanup. Waiting is not proposed as a product fix, and
this comparison cannot establish POCO/Google158 behavior or isolate an upstream
leaf-map patch.
