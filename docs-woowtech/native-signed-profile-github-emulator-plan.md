# Proposed GitHub emulator wiring for signed-profile v3

This is an integration proposal, not an enabled workflow or an Android test result. The isolated candidate is based on `de033d4dfe9a046a0e93b17b59dd9ed5d5047d50`; the current verifier/receipt implementation is at `efdafdac270d1d71d5822f56a200d59e0fab98d8`. Integrate and review the candidate first. Do not use the existing general device helper for this job: it starts a download HTTP fixture and its class-level selector alone cannot establish all 76 results.

## Job placement

After integration, add a separate GitHub-hosted Linux/KVM job to `.github/workflows/woowtechbot-device.yml`, dependent on the existing `build` job. Reuse its exact-SHA `woowtechbot-device-apks-${{ github.sha }}` artifact, existing verified compiler setup and `:app:assembleWoowtechDebug :app:assembleWoowtechDebugAndroidTest -PwoowtechbotTests` build. Include the profile verifier, androidTest source/assets, validator, and this job in the relevant path filters. Keep the profile job separate from the tablet and general device suites.

Use `fail-fast: false` with API matrix `[30, 33, 35, 36]`: API 30 characterizes the minimum platform, 33 the first documented Signature API, and 35/36 the currently configured emulator levels. Record each API independently. An unavailable/incompatible provider is a failed diagnostic with `actual=NOT_RUN`, not a pass or skipped vector. API 30 is not a required release gate until an approved compatibility strategy exists; do not use `continue-on-error` to turn its failed result into a passing check. Passing API 33+ is not assumed before actual receipts are validated.

Provision `platform-tools`, `emulator`, and `system-images;android-${API};default;x86_64` on the GitHub runner; use the existing workflow's KVM permissions and create a disposable AVD under `RUNNER_TEMP`. Boot with snapshots disabled, wait for `sys.boot_completed`, verify `ro.build.version.sdk` equals the matrix API, and install exactly one woowtech debug APK and its androidTest APK. Runner setup and dependency download require network access on GitHub; the selected instrumentation tests themselves do not make network requests or start a server. Do not access a real HA endpoint or inject a release key.

## Exact test and evidence step

With the disposable emulator already booted as `emulator-5554`, APKs installed, `PROFILE_API` set from the matrix, and the repository checked out at the artifact's exact SHA, the following is the intended Linux bash step. It uses a fresh random run ID for every invocation, including reruns and API variants. The test checks only the public fixture key packaged in the test APK.

```bash
set -euo pipefail
serial=emulator-5554
evidence="$RUNNER_TEMP/profile-wire-${PROFILE_API}"
mkdir -p "$evidence"
run_id="pw3_${PROFILE_API}_$(tr -d '-' < /proc/sys/kernel/random/uuid)"
printf '%s\n' "$run_id" > "$evidence/run-id.txt"
printf '%s\n' "$GITHUB_SHA" > "$evidence/source-sha.txt"
printf '%s\n' "$PROFILE_API" > "$evidence/api.txt"

actual_api=$(adb -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r')
test "$actual_api" = "$PROFILE_API"
# The runner owns this disposable emulator and its log buffer.
adb -s "$serial" logcat -c
classes='com.wangzan101.mika.woowbot.BotSignedProfileProviderDeviceTest,com.wangzan101.mika.woowbot.BotSignedProfileWireDeviceTest'
set +e
timeout 1500s adb -s "$serial" shell am instrument -w -r \
  -e class "$classes" -e profileWireRunId "$run_id" \
  io.woowtech.agent.test/androidx.test.runner.AndroidJUnitRunner \
  > "$evidence/instrumentation.txt" 2> "$evidence/adb-stderr.txt"
instrument_rc=$?
adb -s "$serial" logcat -d -v brief -s 'ProfileWireV3:I' '*:S' \
  > "$evidence/logcat.txt" 2> "$evidence/logcat-stderr.txt"
logcat_rc=$?
python3 tools/signed-profile-wire-v3/validate-android-results.py \
  --instrumentation "$evidence/instrumentation.txt" \
  --logcat "$evidence/logcat.txt" --api "$PROFILE_API" --run-id "$run_id" \
  > "$evidence/validation.txt" 2>&1
validation_rc=$?
set -e
printf 'instrument=%s logcat=%s validator=%s\n' \
  "$instrument_rc" "$logcat_rc" "$validation_rc" > "$evidence/exit-codes.txt"
test "$instrument_rc" -eq 0 && test "$logcat_rc" -eq 0 && test "$validation_rc" -eq 0
```

Always upload `profile-wire-${API}` as a separate artifact even when the step fails; terminate the disposable emulator in an `always()` cleanup step. Preserve the raw instrumentation, filtered logcat, validator output, source SHA, API, run ID and exit codes. Do not upload full device logcat, app data, credentials or release signing material. The validator requires a single ordered 77-test run, matching run/test/PID metadata, the exact log tag, and each vector's paired provider and expected/actual record. A failure, provider absence, `NOT_RUN`, missing/mismatched identity, or any malformed/extra terminal receipt fails validation.

Run `PYTHONDONTWRITEBYTECODE=1 python3 tools/signed-profile-wire-v3/test-android-result-validator.py` in the GitHub build job as a fast receipt-parser self-test. The first real run must retain raw evidence: actual AndroidJUnitRunner status-2 and logcat formatting have not yet been verified. If formats differ, keep the job failing, inspect those receipts, and update both producer and validator plus negative tests; never loosen it solely to obtain a green result.
