#!/usr/bin/env bash
# Dedicated, disposable GitHub Linux emulator only; never call this on a developer Mac.
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_OS:-}" != Linux || "$(uname -s)" != Linux ]]; then
  printf '%s\n' 'This runner is restricted to GitHub-hosted Linux.' >&2
  exit 2
fi
: "${ANDROID_HOME:?}" "${RUNNER_TEMP:?}" "${GITHUB_SHA:?}" "${PROFILE_API:?}"
case "$PROFILE_API" in 35|36) ;; *) printf 'Unsupported CI matrix API: %s\n' "$PROFILE_API" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
evidence="$root/profile-wire-evidence"
setup="$RUNNER_TEMP/profile-wire-setup-$PROFILE_API"
mkdir -p "$evidence" "$setup"
printf 'prepare\n' > "$evidence/progress.txt"
printf '%s\n' "$GITHUB_SHA" > "$evidence/source-sha.txt"
printf '%s\n' "$PROFILE_API" > "$evidence/api.txt"
serial=emulator-5554
adb="$ANDROID_HOME/platform-tools/adb"
manager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
avdmanager="$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager"
emulator="$ANDROID_HOME/emulator/emulator"
image="system-images;android-${PROFILE_API};default;x86_64"
export ANDROID_AVD_HOME="$setup/avd-home"
mkdir -p "$ANDROID_AVD_HOME"
emulator_pid=''
cleanup() {
  local result=$?
  printf 'exit=%s\n' "$result" >> "$evidence/progress.txt"
  if [[ -n "$emulator_pid" ]]; then
    kill "$emulator_pid" 2>/dev/null || true
    for ((attempt=0; attempt<20; attempt++)); do
      kill -0 "$emulator_pid" 2>/dev/null || break
      sleep 0.25
    done
    kill -KILL "$emulator_pid" 2>/dev/null || true
    wait "$emulator_pid" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

app_apks=()
test_apks=()
dependency_reports=()
while IFS= read -r -d '' apk; do app_apks+=("$apk"); done < <(find device-apks -type f -name '*-debug.apk' -print0)
while IFS= read -r -d '' apk; do test_apks+=("$apk"); done < <(find device-apks -type f -name '*-androidTest.apk' -print0)
while IFS= read -r -d '' report; do dependency_reports+=("$report"); done < <(find device-apks -type f -name 'profile-wire-dependencies.txt' -print0)
if (( ${#app_apks[@]} != 1 || ${#test_apks[@]} != 1 )); then
  printf 'expected exactly one debug app and one androidTest APK\n' >&2
  exit 1
fi
if (( ${#dependency_reports[@]} != 1 )) ||
   ! grep -Fxq 'test-only tink-android:1.24.0 sha256=86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e transitive=false' "${dependency_reports[0]:-/dev/null}" ||
   ! grep -Fxq 'app debug/release runtime: no com.google.crypto.tink artifacts' "${dependency_reports[0]:-/dev/null}"; then
  printf 'missing or mismatched test-only dependency report\n' >&2
  exit 1
fi
cp "${dependency_reports[0]}" "$evidence/dependencies.txt"
printf 'install-sdk\n' >> "$evidence/progress.txt"
# SDK acquisition is GitHub setup; the selected instrumentation tests have no network calls.
printf 'y\n%.0s' {1..100} > "$setup/sdk-answers.txt"
"$manager" --channel=0 'platform-tools' 'emulator' "$image" < "$setup/sdk-answers.txt" > "$setup/sdk-install.log" 2>&1
printf 'no\n' > "$setup/avd-answer.txt"
"$avdmanager" create avd --force --name profile-wire --path "$ANDROID_AVD_HOME/profile-wire.avd" \
  --package "$image" --device pixel_6 < "$setup/avd-answer.txt" > "$setup/avd-create.log" 2>&1
printf 'boot\n' >> "$evidence/progress.txt"
"$emulator" -avd profile-wire -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot -wipe-data \
  -accel on -gpu swiftshader -memory 2560 -cores 2 -camera-back none -camera-front none \
  > "$setup/emulator.log" 2>&1 &
emulator_pid=$!
booted=false
for ((attempt=0; attempt<140; attempt++)); do
  kill -0 "$emulator_pid" 2>/dev/null || { printf 'emulator exited before boot\n' >&2; exit 1; }
  value=$(timeout 10 "$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)
  if [[ "$value" == 1 ]]; then booted=true; break; fi
  sleep 3
done
[[ "$booted" == true ]] || { printf 'emulator boot timed out\n' >&2; exit 1; }
actual_api=$("$adb" -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r')
[[ "$actual_api" == "$PROFILE_API" ]] || { printf 'unexpected emulator API: %s\n' "$actual_api" >&2; exit 1; }
"$adb" -s "$serial" install -r -t "${app_apks[0]}" > "$setup/install-app.log" 2>&1
"$adb" -s "$serial" install -r -t "${test_apks[0]}" > "$setup/install-tests.log" 2>&1
"$adb" -s "$serial" shell pm list instrumentation > "$setup/instrumentations.txt"
if ! grep -Fq 'instrumentation:io.woowtech.assistant.test/androidx.test.runner.AndroidJUnitRunner (target=io.woowtech.assistant)' "$setup/instrumentations.txt"; then
  printf 'expected instrumentation component not installed\n' >&2; exit 1
fi

run_id="pw3_${PROFILE_API}_$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"
printf '%s\n' "$run_id" > "$evidence/run-id.txt"
printf 'instrument\n' >> "$evidence/progress.txt"
# Isolated, disposable CI emulator: clear its buffer before capturing this one run.
"$adb" -s "$serial" logcat -G 4M > "$setup/logcat-size.log" 2>&1 || true
"$adb" -s "$serial" logcat -c
classes='com.wangzan101.mika.woowbot.BotSignedProfileProviderDeviceTest,com.wangzan101.mika.woowbot.BotSignedProfileWireDeviceTest'
set +e
timeout 1500 "$adb" -s "$serial" shell am instrument -w -r \
  -e class "$classes" -e profileWireRunId "$run_id" \
  io.woowtech.assistant.test/androidx.test.runner.AndroidJUnitRunner \
  > "$evidence/instrumentation.txt" 2> "$evidence/adb-stderr.txt"
instrument_rc=$?
"$adb" -s "$serial" logcat -d -v brief -s 'ProfileWireV3:I' '*:S' \
  > "$evidence/logcat.txt" 2> "$evidence/logcat-stderr.txt"
logcat_rc=$?
PYTHONDONTWRITEBYTECODE=1 python3 tools/signed-profile-wire-v3/validate-android-results.py \
  --instrumentation "$evidence/instrumentation.txt" --logcat "$evidence/logcat.txt" \
  --api "$PROFILE_API" --run-id "$run_id" > "$evidence/validation.txt" 2>&1
validation_rc=$?
set -e
printf 'instrument=%s logcat=%s validator=%s\n' "$instrument_rc" "$logcat_rc" "$validation_rc" > "$evidence/exit-codes.txt"
cat "$evidence/exit-codes.txt"
if (( instrument_rc != 0 || logcat_rc != 0 || validation_rc != 0 )); then
  printf 'profile instrumentation evidence failed validation; see uploaded receipt\n' >&2
  exit 1
fi
printf 'validated\n' >> "$evidence/progress.txt"
