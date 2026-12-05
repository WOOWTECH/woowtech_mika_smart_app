#!/usr/bin/env bash
# Verify the built APK itself; fail closed before it is uploaded.
set -euo pipefail
stage='arguments'
cert_tmp=''
trap 'rc=$?; if [ -n "$cert_tmp" ]; then rm -f "$cert_tmp"; fi; if [ "$rc" -ne 0 ]; then printf "Verification failed at: %s (exit %s)\n" "$stage" "$rc" >&2; fi' EXIT
step() { stage=$1; printf 'Verification: %s\n' "$stage"; }

apk=$1
out=$2
expected_head=$3
build_tools="$ANDROID_HOME/build-tools/35.0.0"
step "source commit format"
[[ "$expected_head" =~ ^[0-9a-f]{40}$ ]] || exit 1
step "source checkout matches CI head"
[[ "$(git rev-parse HEAD)" == "$expected_head" ]] || exit 1
mkdir -p "$out"
step "aapt badging"
"$build_tools/aapt" dump badging "$apk" > "$out/aapt-badging.txt"
step "aapt permissions"
"$build_tools/aapt" dump permissions "$apk" > "$out/aapt-permissions.txt"
step "aapt resources"
"$build_tools/aapt" dump resources "$apk" > "$out/aapt-resources.txt"
step "aapt manifest"
"$build_tools/aapt" dump xmltree "$apk" AndroidManifest.xml > "$out/aapt-manifest.txt"
step "apksigner verification"
"$build_tools/apksigner" verify --verbose --print-certs "$apk" > "$out/apksigner.txt"

step "application ID"
grep -Eq "^package: name='io\.woowtech\.agent\.pocomediaqa' " "$out/aapt-badging.txt"
step 'debuggable'
grep -Fxq 'application-debuggable' "$out/aapt-badging.txt"
step "INTERNET permission"
if ! grep -Fq "uses-permission: name='android.permission.INTERNET'" "$out/aapt-permissions.txt"; then
    echo 'INTERNET permission missing from test APK' >&2
    exit 1
fi
step 'Firebase configuration absent'
if grep -Eq ':string/(google_app_id|google_api_key|gcm_defaultSenderId|project_id)(:|[[:space:]]|$)' "$out/aapt-resources.txt"; then
    echo 'Firebase configuration found in test APK' >&2
    exit 1
fi
step 'Firebase entry points absent'
if grep -Eq 'com\.google\.firebase\.provider\.FirebaseInitProvider|com\.wangzan101\.mika\.woowbot\.push\.BotFirebaseMessagingService' "$out/aapt-manifest.txt"; then
    echo 'Firebase entry point found in test APK' >&2
    exit 1
fi
rm "$out/aapt-resources.txt" "$out/aapt-manifest.txt"
# Check every packaged locale, not just the default launcher label.
step 'application labels'
labels=$(grep -E '^application-label(-[^:]*)?:' "$out/aapt-badging.txt")
[[ -n "$labels" ]] || exit 1
if printf '%s\n' "$labels" | grep -Eqv "^application-label(-[^:]*)?:'WOOWTECH TEST'$"; then
    echo 'Unexpected localized application label' >&2
    exit 1
fi
step "signer count"
[[ $(grep -c '^Signer #[0-9]* certificate SHA-256 digest:' "$out/apksigner.txt") -eq 1 ]] || exit 1
step "APK certificate digest"
apk_cert=$(sed -n 's/^Signer #1 certificate SHA-256 digest: //p' "$out/apksigner.txt" | tr '[:upper:]' '[:lower:]')
step "runner debug certificate"
[[ "${CI_DEBUG_KEYSTORE:-}" == "$RUNNER_TEMP/woowtech-ci-debug.keystore" && -f "$CI_DEBUG_KEYSTORE" ]] || {
    echo 'Runner debug keystore missing or path invalid' >&2; exit 1;
}
cert_tmp=$(mktemp "$RUNNER_TEMP/woowtech-debug-cert.XXXXXX")
if ! keytool -exportcert -storetype PKCS12 -keystore "$CI_DEBUG_KEYSTORE" -alias androiddebugkey \
    -storepass android -file "$cert_tmp" >/dev/null 2>&1; then
    echo 'Failed to export public certificate from runner debug keystore' >&2; exit 1
fi
debug_cert=$(sha256sum "$cert_tmp" | awk '{print $1}')
step "certificate format and debug key match"
[[ "$apk_cert" =~ ^[0-9a-f]{64}$ ]] || exit 1
[[ "$apk_cert" == "$debug_cert" ]] || { echo "APK certificate does not match runner debug key" >&2; exit 1; }

step "copy verified APK and generate checksum"
cp "$apk" "$out/woowtech-TEST-debug.apk"
(cd "$out" && sha256sum woowtech-TEST-debug.apk > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)
step "write artifact metadata"
cat > "$out/README.txt" <<NOTE
WOOWTECH TEST — debug APK for device testing only
Source commit: $expected_head
GitHub run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID (attempt $GITHUB_RUN_ATTEMPT)
Application ID: io.woowtech.agent.pocomediaqa
Signing certificate SHA-256: $apk_cert
The runner creates a debug key; its certificate may differ on each CI run.
A later build may not update this installation or retain its data. Do not assume update compatibility.
Disposable synthetic QA APK; not an update for an installed owner App.
Product entry uses website mode; legacy native pairing/store suites are diagnostic fixtures.
APK verification alone does not establish website, TalkBack or physical-device acceptance.
Firebase configuration is absent. Product server settings are unchanged.
NOTE
cat "$out/README.txt"
cat "$out/SHA256SUMS.txt"
