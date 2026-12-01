#!/usr/bin/env bash
# Verify the built APK itself; fail closed before it is uploaded.
set -euo pipefail

apk=$1
out=$2
expected_head=$3
build_tools="$ANDROID_HOME/build-tools/35.0.0"
[[ "$expected_head" =~ ^[0-9a-f]{40}$ ]] || exit 1
[[ "$(git rev-parse HEAD)" == "$expected_head" ]] || exit 1
mkdir -p "$out"
"$build_tools/aapt" dump badging "$apk" > "$out/aapt-badging.txt"
"$build_tools/aapt" dump permissions "$apk" > "$out/aapt-permissions.txt"
"$build_tools/aapt" dump resources "$apk" > "$out/aapt-resources.txt"
"$build_tools/aapt" dump xmltree "$apk" AndroidManifest.xml > "$out/aapt-manifest.txt"
"$build_tools/apksigner" verify --verbose --print-certs "$apk" > "$out/apksigner.txt"

grep -Eq "^package: name='io\.woowtech\.agent\.dev' " "$out/aapt-badging.txt"
grep -Fxq 'application-debuggable' "$out/aapt-badging.txt"
if ! grep -Fq "uses-permission: name='android.permission.INTERNET'" "$out/aapt-permissions.txt"; then
    echo 'INTERNET permission missing from test APK' >&2
    exit 1
fi
if grep -Eq ':string/(google_app_id|google_api_key|gcm_defaultSenderId|project_id)(:|[[:space:]]|$)' "$out/aapt-resources.txt"; then
    echo 'Firebase configuration found in test APK' >&2
    exit 1
fi
if grep -Eq 'com\.google\.firebase\.provider\.FirebaseInitProvider|com\.wangzan101\.mika\.woowbot\.push\.BotFirebaseMessagingService' "$out/aapt-manifest.txt"; then
    echo 'Firebase entry point found in test APK' >&2
    exit 1
fi
rm "$out/aapt-resources.txt" "$out/aapt-manifest.txt"
# Check every packaged locale, not just the default launcher label.
labels=$(grep -E '^application-label(-[^:]*)?:' "$out/aapt-badging.txt")
[[ -n "$labels" ]] || exit 1
if printf '%s\n' "$labels" | grep -Ev "^application-label(-[^:]*)?:'WOOWTECH TEST'$"; then
    echo 'Unexpected localized application label' >&2
    exit 1
fi
[[ $(grep -c '^Signer #[0-9]* certificate SHA-256 digest:' "$out/apksigner.txt") -eq 1 ]] || exit 1
apk_cert=$(sed -n 's/^Signer #1 certificate SHA-256 digest: //p' "$out/apksigner.txt" | tr '[:upper:]' '[:lower:]')
debug_cert=$(keytool -list -v -keystore "$HOME/.android/debug.keystore" -alias androiddebugkey -storepass android | sed -n 's/^[[:space:]]*SHA256: //p' | tr -d ':' | tr '[:upper:]' '[:lower:]')
[[ "$apk_cert" =~ ^[0-9a-f]{64}$ ]] || exit 1
[[ "$apk_cert" == "$debug_cert" ]] || { echo "APK certificate does not match runner debug key" >&2; exit 1; }

cp "$apk" "$out/woowtech-TEST-debug.apk"
(cd "$out" && sha256sum woowtech-TEST-debug.apk > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)
cat > "$out/README.txt" <<NOTE
WOOWTECH TEST — debug APK for device testing only
Source commit: $expected_head
GitHub run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID (attempt $GITHUB_RUN_ATTEMPT)
Application ID: io.woowtech.agent.dev
Signing certificate SHA-256: $apk_cert
The runner creates a debug key; its certificate may differ on each CI run.
A later build may not update this installation or retain its data. Do not assume update compatibility.
Intended for native pairing and existing chat tests with the selected service.
Full workspace integration is not yet connected; workspace availability is not established.
Firebase configuration is absent. Product server settings are unchanged.
NOTE
cat "$out/README.txt"
cat "$out/SHA256SUMS.txt"
