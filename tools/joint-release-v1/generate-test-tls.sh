#!/usr/bin/env bash
# Fresh synthetic test keys only. Output is for the test APK, never an application APK.
set -euo pipefail
: "${1:?usage: generate-test-tls.sh OUTPUT_DIRECTORY}"
: "${TMPDIR:?set TMPDIR to a scratch directory}"
output=$1
scratch=$(mktemp -d "$TMPDIR/joint-tls-XXXXXX")
trap 'rm -rf "$scratch"' EXIT
umask 077
mkdir -p "$output"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Synthetic joint test CA' \
  -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -keyout "$scratch/ca.key" -out "$scratch/ca.pem" > /dev/null 2>&1
openssl req -new -newkey rsa:2048 -nodes -subj '/CN=fixture.test' \
  -keyout "$scratch/server.key" -out "$scratch/server.csr" > /dev/null 2>&1
cat > "$scratch/leaf.ext" <<'EXT'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:fixture.test
EXT
openssl x509 -req -in "$scratch/server.csr" -CA "$scratch/ca.pem" -CAkey "$scratch/ca.key" -CAcreateserial \
  -days 1 -sha256 -extfile "$scratch/leaf.ext" -out "$scratch/server.pem" > /dev/null 2>&1
openssl x509 -in "$scratch/ca.pem" -outform DER -out "$output/ca.der"
openssl pkcs12 -export -inkey "$scratch/server.key" -in "$scratch/server.pem" -certfile "$scratch/ca.pem" \
  -name synthetic -passout pass:synthetic-only -out "$output/server.p12"
