#!/bin/zsh
# Creates a self-signed code-signing certificate in its own keychain file, so
# WhistleMeet.app keeps the same identity across rebuilds and macOS remembers
# its Screen Recording / Microphone permissions.
#
# * Lives in ~/Library/Keychains/whistlemeet-signing.keychain-db, separate from
#   your login keychain; it is not added to the keychain search list and is not
#   marked as trusted anywhere.
# * Only used by mac/build_app.sh. Delete that file to remove it again.
set -euo pipefail

NAME="WhistleMeet Local Signing"
KC="$HOME/Library/Keychains/whistlemeet-signing.keychain-db"
KCPASS="whistlemeet-local"   # protects only this throwaway signing key
OPENSSL=/usr/bin/openssl     # LibreSSL: writes .p12 files macOS can import

if [ -f "$KC" ] && security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "Signing identity already exists in $KC"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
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
subjectKeyIdentifier = hash
EOF

$OPENSSL req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
$OPENSSL pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/id.p12" -passout pass:p12pass

rm -f "$KC"
security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings "$KC"            # no auto-lock timeout
security unlock-keychain -p "$KCPASS" "$KC"
security import "$TMP/id.p12" -k "$KC" -P p12pass -T /usr/bin/codesign >/dev/null
# Let codesign use the key without a GUI prompt.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null

echo "Created signing identity \"$NAME\" in $KC"
