#!/bin/sh
# One-time: create a self-signed code-signing identity so every build of MyScreen has the same
# signature, and macOS keeps its Screen Recording permission across rebuilds.
#
# Local only, no Apple account, no admin rights, no password prompts: the identity lives in its own
# keychain (~/Library/Keychains/myscreen-signing.keychain-db) that the build unlocks itself.
# Undo: security delete-keychain ~/Library/Keychains/myscreen-signing.keychain-db
set -eu
NAME="MyScreen Local Signing"
KC="$HOME/Library/Keychains/myscreen-signing.keychain-db"
KCPASS="myscreen"  # guards nothing secret: the key only signs this app on this Mac

if [ -f "$KC" ] && security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
    echo "\"$NAME\" already exists in $KC"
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
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
P12PASS=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
    -passout "pass:$P12PASS" -out "$TMP/id.p12" 2>/dev/null

[ -f "$KC" ] || security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings "$KC"  # no auto-lock timeout
security unlock-keychain -p "$KCPASS" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$P12PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null
echo "Created \"$NAME\". Run ./scripts/install.sh, then allow Screen Recording one last time."
