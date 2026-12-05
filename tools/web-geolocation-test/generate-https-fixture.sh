#!/usr/bin/env bash
# GitHub-only, disposable emulator fixture. Never use for an app release.
set -euo pipefail
test "${CI:-}" = true && test "${GITHUB_ACTIONS:-}" = true
: "${RUNNER_TEMP:?}"
scratch=$(mktemp -d "$RUNNER_TEMP/geo-tls-XXXXXX")
trap 'rm -rf "$scratch"' EXIT
umask 077
res=app/src/syntheticGeolocation/res
assets=app/src/androidTest/assets/woowbot/geolocation-tls
mkdir -p "$res/raw" "$res/xml" "$assets"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Disposable geo fixture CA' \
  -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -keyout "$scratch/ca.key" -out "$scratch/ca.pem" >/dev/null 2>&1
openssl req -new -newkey rsa:2048 -nodes -subj '/CN=10.0.2.15' \
  -keyout "$scratch/server.key" -out "$scratch/server.csr" >/dev/null 2>&1
cat > "$scratch/leaf.ext" <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:10.0.2.15
EOF
openssl x509 -req -in "$scratch/server.csr" -CA "$scratch/ca.pem" -CAkey "$scratch/ca.key" -CAcreateserial \
  -days 1 -sha256 -extfile "$scratch/leaf.ext" -out "$scratch/server.pem" >/dev/null 2>&1
openssl x509 -in "$scratch/ca.pem" -outform DER -out "$res/raw/synthetic_geo_ca.der"
openssl pkcs12 -export -inkey "$scratch/server.key" -in "$scratch/server.pem" -certfile "$scratch/ca.pem" \
  -name synthetic -passout pass:synthetic-only -out "$assets/server.p12"
# The selected file-picker regression uses this existing asset path. Both local
# fixture servers use the same ephemeral CA and IP SAN; no second trust policy.
mkdir -p app/src/androidTest/assets/woowbot/web-login-tls
cp "$assets/server.p12" app/src/androidTest/assets/woowbot/web-login-tls/server.p12
cat > "$res/xml/network_security_config.xml" <<'EOF'
<network-security-config><base-config cleartextTrafficPermitted="true"><trust-anchors>
    <certificates src="system"/><certificates src="@raw/synthetic_geo_ca"/>
</trust-anchors></base-config></network-security-config>
EOF
