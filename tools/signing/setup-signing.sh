#!/bin/zsh
# Creates a stable local signing identity ONCE (no Apple account needed).
#
# Why? With ad hoc signing the "designated requirement" changes with every build;
# macOS then forgets the microphone permission (Apple TN3127). With a self-signed
# certificate of its own the identity stays the same across rebuilds.
#
# What happens (all of it can be undone with tools/signing/remove-signing.sh):
# - its own keychain ~/Library/Keychains/tastenweg-dev.keychain-db
#   (NOT the login keychain, NOT in the search list, no trust settings)
# - password of this keychain: random, in tools/signing/.keychain-password (ignored by git)
#
# Keychain and certificate have the app's old name (Tastenweg). Renaming them would create a
# new identity, and the microphone permission would have to be granted again.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
KC_NAME="tastenweg-dev.keychain"
KC="$HOME/Library/Keychains/tastenweg-dev.keychain-db"
PWFILE="$DIR/.keychain-password"
CN="Tastenweg Lokale Signatur"
if [[ -f "$KC" ]]; then echo "Keychain already exists: $KC"; exit 0; fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
openssl rand -hex 24 > "$PWFILE"; chmod 600 "$PWFILE"
PW="$(cat "$PWFILE")"
P12PW="$(openssl rand -hex 16)"
/opt/homebrew/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -subj "/CN=$CN" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
/opt/homebrew/bin/openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$CN" -out "$TMP/id.p12" -passout "pass:$P12PW"
security create-keychain -p "$PW" "$KC_NAME"
security set-keychain-settings "$KC"            # don't force automatic locking
security unlock-keychain -p "$PW" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$P12PW" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KC" >/dev/null
echo "Done. Identity:"
security find-identity -p codesigning "$KC"
