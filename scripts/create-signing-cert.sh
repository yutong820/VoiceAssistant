#!/bin/bash
# One-time setup: creates a self-signed code-signing certificate "VoiceAssistant Dev"
# in your login keychain. build-app.sh signs with it, so macOS recognises every rebuild
# as the same app and keeps its microphone and accessibility permissions.
# The certificate is only used locally for signing; it is not trusted for anything else.
set -euo pipefail

NAME="VoiceAssistant Dev"
if security find-identity -p codesigning | grep -q "\"${NAME}\""; then
    echo "'${NAME}' already exists."
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = ${NAME}
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
PASS="voiceassistant"
# 3DES/SHA1 so that macOS `security import` can read it (it rejects OpenSSL 3's AES default).
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
    -name "${NAME}" -out "$TMP/cert.p12" -passout pass:"$PASS"

security import "$TMP/cert.p12" -k ~/Library/Keychains/login.keychain-db \
    -P "$PASS" -T /usr/bin/codesign

echo "Created '${NAME}'. Now run scripts/build-app.sh."
