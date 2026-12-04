#!/bin/zsh
# Makes a self-signed code-signing certificate, "Muriflora Local Signing", in your login keychain.
# make-app.sh signs with it, so macOS keeps Muriflora's permissions (Microphone, Screen Recording,
# Accessibility) across rebuilds. Without it, the app is signed ad hoc and asks again after every build.
# The certificate only works on this Mac and doesn't need to be trusted.
set -euo pipefail
NAME="Muriflora Local Signing"
if security find-identity -p codesigning | grep -q "$NAME"; then echo "Already have \"$NAME\"."; exit 0; fi
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cat > "$W/cfg.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/key.pem" -out "$W/cert.pem" -days 3650 -config "$W/cfg.cnf" 2>/dev/null
PASS=$(openssl rand -hex 16)
# -legacy: macOS's keychain can't read OpenSSL 3's default PKCS#12 encryption
LEGACY=$(openssl version | grep -q "^OpenSSL 3" && echo "-legacy" || true)
openssl pkcs12 -export $LEGACY -inkey "$W/key.pem" -in "$W/cert.pem" -out "$W/id.p12" -passout "pass:$PASS" -name "$NAME"
security import "$W/id.p12" -k ~/Library/Keychains/login.keychain-db -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Made \"$NAME\". Now run tools/make-app.sh."
