#!/bin/zsh
# Creates a self-signed code-signing certificate "magicos Local Signing" in the login keychain.
# Why: macOS ties Accessibility/Automation permissions to the app's signature. Ad-hoc signatures
# change on every build, so permissions would be lost each time. A fixed certificate keeps them.
# Only needed if you don't have an "Apple Development" certificate (Xcode → Settings → Accounts).
set -euo pipefail
NAME="magicos Local Signing"

if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "Zertifikat \"$NAME\" existiert bereits."; exit 0
fi

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg" <<CFG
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
CFG
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS=magicos
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout pass:$PASS \
  -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1  # legacy format the macOS keychain can read
security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db -P $PASS -T /usr/bin/codesign
echo "✓ Zertifikat \"$NAME\" angelegt."
