#!/usr/bin/env bash
# Disposable CI fixture only: never use with a production or real service.
set -euo pipefail
: "${TMPDIR:?set TMPDIR to a scratch directory}"
scratch=$(mktemp -d "$TMPDIR/play-web-fixture-XXXXXX")
trap 'rm -rf "$scratch"' EXIT
umask 077
res=app/src/syntheticWebLogin/res/raw
assets=app/src/androidTest/assets/woowbot/web-login-tls
mkdir -p "$res" "$assets"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Synthetic Play WebView CA' \
  -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -keyout "$scratch/ca.key" -out "$scratch/ca.pem" >/dev/null 2>&1
openssl req -new -newkey rsa:2048 -nodes -subj '/CN=10.0.2.15' \
  -keyout "$scratch/server.key" -out "$scratch/server.csr" >/dev/null 2>&1
cat > "$scratch/leaf.ext" <<'EXT'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:10.0.2.15
EXT
openssl x509 -req -in "$scratch/server.csr" -CA "$scratch/ca.pem" -CAkey "$scratch/ca.key" -CAcreateserial \
  -days 1 -sha256 -extfile "$scratch/leaf.ext" -out "$scratch/server.pem" >/dev/null 2>&1
cp "$scratch/ca.pem" "$res/synthetic_web_ca.pem"
openssl pkcs12 -export -inkey "$scratch/server.key" -in "$scratch/server.pem" -certfile "$scratch/ca.pem" \
  -name synthetic -passout pass:synthetic-only -out "$assets/server.p12"
