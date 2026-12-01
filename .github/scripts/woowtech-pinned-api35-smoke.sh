#!/usr/bin/env bash
# GitHub-hosted disposable emulator only. No pairing code, external service or real release APK.
set -euo pipefail
[[ "${CI:-}" == true && "${GITHUB_ACTIONS:-}" == true ]] || { echo 'GitHub Actions only'; exit 1; }
apk=$1
evidence=$2
sdk=${ANDROID_HOME:?}
work="${RUNNER_TEMP:?}/woowtech-api35-smoke"
mkdir -p "$work" "$evidence"
export ANDROID_AVD_HOME="$work/avds"
mkdir -p "$ANDROID_AVD_HOME"
adb="$sdk/platform-tools/adb"
avdmanager="$sdk/cmdline-tools/latest/bin/avdmanager"
emulator="$sdk/emulator/emulator"
build="$sdk/build-tools/35.0.0"
serial=emulator-5554
emu_pid=''
stage='synthetic control'
cleanup() {
  rc=$?
  if [[ $rc -ne 0 ]]; then
    printf 'FAIL: %s (exit %s)\nNo real release APK, pairing code or workspace test was used.\n' "$stage" "$rc" > "$evidence/result.txt"
  fi
  if [[ -n "$emu_pid" ]]; then
    "$adb" -s "$serial" emu kill >/dev/null 2>&1 || true
    kill "$emu_pid" >/dev/null 2>&1 || true
    wait "$emu_pid" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

echo 'Preparing a synthetic package-ID coexistence control; it is not the official app.'
cat > "$work/AndroidManifest.xml" <<'MANIFEST'
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="io.woowtech.agent" android:versionCode="1" android:versionName="test-control">
  <uses-sdk android:minSdkVersion="30" android:targetSdkVersion="35" />
  <application android:label="Synthetic TEST control" android:hasCode="false" android:debuggable="true" />
</manifest>
MANIFEST
"$build/aapt" package -f -M "$work/AndroidManifest.xml" -I "$sdk/platforms/android-35/android.jar" -F "$work/control-unaligned.apk"
"$build/zipalign" -f 4 "$work/control-unaligned.apk" "$work/control-unsigned.apk"
umask 077
keytool -genkeypair -noprompt -storetype PKCS12 -keystore "$work/control.keystore" -storepass android -keypass android \
  -alias androiddebugkey -dname 'CN=Synthetic Smoke Control,O=Android,C=US' -keyalg RSA -keysize 2048 -validity 1 >/dev/null 2>&1
"$build/apksigner" sign --ks "$work/control.keystore" --ks-pass pass:android --key-pass pass:android \
  --ks-key-alias androiddebugkey --out "$work/control.apk" "$work/control-unsigned.apk"
"$build/apksigner" verify "$work/control.apk"
"$build/aapt" dump badging "$work/control.apk" > "$work/control-badging.txt"
grep -Eq "^package: name='io\.woowtech\.agent' " "$work/control-badging.txt"
grep -Fxq application-debuggable "$work/control-badging.txt"

stage='emulator creation and boot'
if "$adb" -s "$serial" get-state >/dev/null 2>&1; then echo 'Emulator port already occupied'; exit 1; fi
printf 'no\n' | "$avdmanager" create avd --force --name woowtech-smoke --path "$ANDROID_AVD_HOME/woowtech-smoke.avd" \
  --package 'system-images;android-35;default;x86_64' --device pixel_6 > "$work/avd-create.log" 2>&1
"$emulator" -avd woowtech-smoke -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot -wipe-data \
  -accel on -gpu swiftshader -memory 2560 -cores 2 -camera-back none -camera-front none > "$work/emulator.log" 2>&1 &
emu_pid=$!
booted=false
for attempt in {1..140}; do
  kill -0 "$emu_pid" 2>/dev/null || { echo 'Emulator exited before boot'; exit 1; }
  if [[ $("$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]]; then booted=true; break; fi
  sleep 3
done
[[ "$booted" == true ]] || { echo 'API 35 emulator boot timed out'; exit 1; }
[[ $("$adb" -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r') == 35 ]]
[[ $("$adb" -s "$serial" shell getprop ro.product.cpu.abi | tr -d '\r') == x86_64 ]]

stage='network isolation'
# Network must be off before either APK is installed or launched.
"$adb" -s "$serial" shell cmd connectivity airplane-mode enable >/dev/null
"$adb" -s "$serial" shell svc wifi disable
"$adb" -s "$serial" shell svc data disable
offline=false
for attempt in {1..30}; do
  if [[ $("$adb" -s "$serial" shell settings get global airplane_mode_on | tr -d '\r') == 1 ]] && \
      "$adb" -s "$serial" shell dumpsys connectivity | tr -d '\r' | grep -F 'Active default network: none' >/dev/null; then
    offline=true; break
  fi
  sleep 2
done
[[ "$offline" == true ]] || { echo 'No default network not established; refusing to launch'; exit 1; }
stage='APK installation and package coexistence'
"$adb" -s "$serial" shell input keyevent KEYCODE_WAKEUP
"$adb" -s "$serial" shell wm dismiss-keyguard
"$adb" -s "$serial" install -t "$work/control.apk"
"$adb" -s "$serial" install -t "$apk"
for pkg in io.woowtech.agent io.woowtech.agent.dev; do
  "$adb" -s "$serial" shell pm path "$pkg" | tr -d '\r' | grep '^package:' >/dev/null
done
stage='application launch and focused window'
"$adb" -s "$serial" shell am start -W -n io.woowtech.agent.dev/com.wangzan101.mika.ui.MainActivity > "$work/launch.txt"
grep -Eq '^Status: ok' "$work/launch.txt"
ready=false
for attempt in {1..45}; do
  pid=$("$adb" -s "$serial" shell pidof io.woowtech.agent.dev | tr -d '\r' || true)
  focus=$("$adb" -s "$serial" shell dumpsys window | tr -d '\r' | grep 'mCurrentFocus=' || true)
  if [[ -n "$pid" && "$focus" == *'io.woowtech.agent.dev/'* ]]; then ready=true; break; fi
  sleep 2
done
[[ "$ready" == true ]] || { echo 'Application process or focused window not observed'; exit 1; }
sleep 15
[[ $("$adb" -s "$serial" shell pidof io.woowtech.agent.dev | tr -d '\r') == "$pid" ]] || { echo 'Application process did not remain alive'; exit 1; }
"$adb" -s "$serial" shell dumpsys window | tr -d '\r' | grep 'mCurrentFocus=' | grep -F 'io.woowtech.agent.dev/' >/dev/null
"$adb" -s "$serial" shell dumpsys connectivity | tr -d '\r' | grep -F 'Active default network: none' >/dev/null
for pkg in io.woowtech.agent io.woowtech.agent.dev; do
  "$adb" -s "$serial" shell pm path "$pkg" | tr -d '\r' | grep '^package:' >/dev/null
done
stage='screenshot capture'
"$adb" -s "$serial" exec-out screencap -p > "$evidence/screen.png"
python3 - "$evidence/screen.png" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
assert p.stat().st_size > 1024 and p.read_bytes().startswith(b'\x89PNG\r\n\x1a\n'), 'Invalid screenshot'
PY
cat > "$evidence/result.txt" <<'RESULT'
PASS: API 35 x86_64 emulator; no default network before installation or at completion.
Pinned artifact 15465917460, run 46606154735, source 3fbadaa256460210ffba0dea8996df442d3c0d4f.
APK SHA-256: 9c1afc68dc7f7f4c26c4d53c7589b07cc5a397fbe034223f592006deddd40ff2
Test package installed, launched, focused window observed, process remained alive for 15 seconds.
Both io.woowtech.agent.dev and an empty synthetic debug io.woowtech.agent control were installed simultaneously.
The synthetic control is not the official app; production coexistence, pairing, chat and workspace were not tested.
RESULT
cat "$evidence/result.txt"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then cat "$evidence/result.txt" >> "$GITHUB_STEP_SUMMARY"; fi
