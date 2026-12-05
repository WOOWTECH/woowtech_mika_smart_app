This candidate separates explicit predecessor AX traversal from warm WebView host
lifetime. It is test-only; the first recorded pair below was ineligible because
runner cleanup failed. It does not change the product, the previous warm/reset method, its parser, or its receipts.

Use two fresh default API35 GitHub AVDs with the same newly built APK pair and
`com.android.webview` **124.0.6367.219**. The runner rejects other providers before
installing the app. Do not replace an already passing reset/provider experiment
with this result or infer a leaf-cache fix from either arm.

```
python3 .github/scripts/web-ax-query-history.py <apk-directory> traverse
python3 .github/scripts/web-ax-query-history.py <apk-directory> no_query
```

Each invocation selects exactly:

```
com.wangzan101.mika.woowbot.BotWebAxQueryHistoryDeviceTest#textareaActionClickAfterElevenHosts
-e enableReaderLikeService true
-e enableWebViewAxQueryHistory true
-e axQueryHistoryArm traverse|no_query
```

The enclosing workflow owns APK build/artifact source binding. The runner verifies checkout
HEAD against GITHUB_SHA, both APK package names before installation, hashes/sizes,
the exact isolated instrumentation target, emulator-5554/qemu/API35 and provider124.
It calls instrumentation once (900s outer limit), saves partial stdout/stderr on
timeout and never retries. Before installation it saves the exact prior secure
enabled_accessibility_services and accessibility_enabled values. Its finally block
has a45s cleanup budget: independently force-stop the exact QA and test packages,
verify both processes and active instrumentation absent, then restore/read back each
setting independently. Unknown process state prevents restoration and fails cleanup;
one failed setting write does not suppress the other key. Raw output is saved before
cleanup/auditing; cleanup and auditor errors cannot promote the functional outcome.
A valid target failure still returns a failing runner.
No workflow is added by this slice.

Both arms retain one warm test-host process for eleven no-input predecessors and a
twelfth target. Instrumentation and the bound reader have different PIDs. Every
Activity has a unique instance token and null saved state; every close requires
the existing complete destroy ACK. Reader process/service lifetime/generation and
observed UI settings must remain unchanged. No process is deliberately terminated
during the experiment; the runner stops isolated packages only at final cleanup.

The new host protocol is available only with both processLifetimeOptIn and
axQueryHistoryOptIn, and rejects exitAfterClose. It reuses the existing explicit
sender UID/package check, instance/nonce and a fresh UUID request id, monotonically
increasing request number (max1024/host), a <=1500ms server admission deadline and
an exact ResultReceiver reply. It copies the existing periodic read-only JS/native
observation; the request does not initiate a JS call, node query, action or focus.
Snapshot data is <=8192 bytes, <=500ms old at reply and <=750ms at client receipt.
No sequence or sampling timestamp is added to the visible native probe TextView.
Expired/duplicate/invalid requests do not obtain a usable observation. Missing,
duplicate or malformed replies make the experiment ineligible.

Native/DOM readiness is obtained by this side channel in **both arms**, with the
same 35s bound. Once ready, each predecessor has three scheduled samples at offsets
0,3000,6000ms, with at most500ms scheduling lateness and2500ms per slot; it closes
after9000ms (at most500ms lateness). A missed/incomplete slot fails the control;
there is no catch-up traversal. `traverse` additionally performs one complete
256-node/32-depth/1000ms-budget AX walk per slot, totalling33 predecessor walks.
`no_query` never obtains a UIAutomation root for predecessors, reports `ax:null`,
and totals0. An empty but complete predecessor subtree is recorded, not counted as
successful accessibility activation. Public OS IPC can outlast the budget; this
invalidates the schedule rather than providing an OS cancellation guarantee.

After close11 both arms sample process liveness20 times over the same2s interval
(at most500ms scheduling lateness).
Target12 retains the original35s editable wait, one ACTION_CLICK, and the8s DOM
focus/focusin assertion. No input, manual InputConnection, DOM mutation, cache clear,
provider getter, node refresh, focus fallback or click retry is introduced. All
target AX waits remain bounded, and the original assertion is thrown after cleanup.

Telemetry key: `webview_ax_query_history`, schema1, max128KiB, one status2 JSON bound
inside the exact method. `web-ax-query-history-results.py.audit(raw, arm)` returns:

```
{valid, errors, observed, contrastEligible, targetPassed, record?}
```

`valid=true,targetPassed=false` means a complete, eligible **failed** target, not a
pass. Failed setup, unknown observations, missed schedules, changed identities or
cleanup errors must not be interpreted as an arm comparison. JUnit outcome and
record outcome must agree; duplicate/malformed/out-of-method/postterminal receipts
are rejected. Class-level cleanup failures remain instrumentation failures.

The record retains the previous identity/cleanup vocabulary but is independently
versioned: `cycles[12]`, `readerBefore/After`, `boundary`, settings/fixture hashes,
manualConnections0, actionAttempts0|1 and originalFailureRetained. Additional fields:

- `measurementValid`, `targetObservationValid`, `explicitPredecessorTraversals`,
  `targetTraversals`, fixed `schedule`, and scope
  `explicit_predecessor_ax_traversal_not_all_system_queries`.
- Each cycle has a side-channel `ready` sample. Each predecessor has `sampling`
  with startMs/elapsedMs/verified and three ordered slots (offset/actual start/end).
- Every sample includes `snapshot` request/sample numbers and monotonic times,
  fixed native/DOM booleans/counts, `axQueried` and `ax` (null or bounded counts).
- The target additionally retains beforeAction/afterAction and failurePhase/errorType
  as applicable. Only the last bounded wait sample is retained, not every frame.

Interpretation: if traversal fails while no_query passes, explicit query history is
associated with the symptom under this stimulus. It does not establish a particular
cache or dismiss the failure as harmless: real accessibility clients also traverse.
If both fail, explicit test traversal is not necessary. If neither fails, the pair
does not reproduce and provides no product fix. OS-initiated accessibility queries
are not suppressed or measured. The periodic JS/probe and timing remain potential
measurement effects shared by both arms. This is not a replay of cbe's schedule,
physical POCO158 testing, actual TalkBack gestures or Chinese IME acceptance.

Cleanup-only correction after run47452449809 (source8944ea8b): both target methods
passed and measurement auditing accepted traverse33/no_query0. Both runner receipts
reported `verify-stop: ValueError`, `processesStopped=false`, skipped setting
restoration and `contrastEligible=false`. Preserve those complete-run failures.
The old runner did not save stop command output, so the source mismatch below does
not establish the unique cause of either actual ValueError.

Android15r1 primary source supports `dumpsys activity processes <package>`:

- [ActivityManagerService.java:10916–10926](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/services/core/java/com/android/server/am/ActivityManagerService.java#10916)
  dispatches `processes`/`p` and accepts the exact package filter. Its unknown-command
  branch at11040–11051 tries an activity/shell command; it is not an instrumentation
  listing. The old `ACTIVITY MANAGER INSTRUMENTATION` header has no matching emitter.
- [ProcessList.java:4441/4487/4520](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/services/core/java/com/android/server/am/ProcessList.java#4441)
  emits `ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)`, calls
  `dumpActiveInstruments`, then delegates the final process details to AMS.
- [AMS:11239–11262](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/services/core/java/com/android/server/am/ActivityManagerService.java#11239)
  includes an active instrument when either its instrumentation package or target
  package matches, and emits `Active instrumentation:`. The unconditional
  `mForceBackgroundCheck=true|false` at11501 terminates this process dump.

Decoded official source SHA256 values (not runtime/provider attribution):
AMS `e713ead4798bf56ec8b590202e3473384eb8d1f4986a2b05c5124c3acb824285`
(949150 bytes, matching the locally saved android15-ams-source/source.json);
ProcessList `f4ed9143138c6ef1120e53c4d019043ca0ab5763ba4b4cc2c96f0370893c7faf`
(266437 bytes, fetched from the same fixed official tag).

The corrected cleanup retains its45s overall deadline, <=8s command timeout and
<=5 read-only polls. Each poll reads `ps -A -o NAME` and both exact QA/test package
process dumps. A valid ps header and init row, complete exact process-dump framing,
zero command exit code and empty stderr are required. Exact package names and their
colon-suffixed child processes block restoration; unrelated prefix lookalikes do
not. Either active-instrumentation section blocks restoration. Unknown output,
missing footer, command error/timeout, invalid encoding or receipt truncation must
never count as absence. The two settings are restored independently only after
confirmed absence; cleanup failure still invalidates the comparison.

`cleanup.stopObservations` is additive schema1 inside the existing runner receipt:
fixed command/step/poll, exitCode, timedOut, errorType, durationMs, stdout/stderr,
stream byte counts and truncated. Only the force-stop/ps/filtered-process-dump
commands are captured, never the prior secure-setting values. Retained raw bytes
are capped at64KiB stdout and4KiB stderr per command and256KiB total, with at most17
records. Temporary command-output files avoid unbounded in-memory pipe capture;
the byte caps govern the retained receipt, not an OS IPC hard limit or a disk quota.
Any over-cap output invalidates cleanup rather than certifying a partial dump.
Output/error observations are retained even on failed commands and timeouts.

Offline checks cover the official header/footer, missing/unknown/duplicate framing,
active instrumentation in either package, exact/colon process boundaries, failed
commands and stderr, timeout, both byte caps, independently restored settings and
preservation of the original method outcome. They use subprocess fakes, not an AVD.
This change modifies only final runner cleanup and its diagnostics/tests; APKs,
selectors, instrumentation scheduling, functional assertions and method parser are
unchanged. New on-device cleanup verification remains pending the parent's CI.

Local validation for this cleanup candidate:
`python3 .github/scripts/test-web-ax-query-history-results.py` passed27 tests. Python syntax
compilation and `git diff --check` passed. An AST comparison confirms the runner's
`main()` is unchanged. Read-only replay of both8944 raw instrumentation logs still
returns method-valid/target-passed, while their saved run receipts remain invalid
and comparison-ineligible because cleanup failed. No old receipt was rewritten;
no instrumentation, device, Gradle or CI was run locally.
