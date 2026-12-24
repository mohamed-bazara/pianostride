#!/bin/zsh
# Builds Pianostride.app, signs it with the stable local identity and puts it in
# build/Pianostride.app. Optional: --install copies it to ~/Applications.
# Usage: tools/build-app.sh [Debug|Release] [--install] [--open]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONF="${1:-Release}"
# Keychain and certificate keep the app's old name: a new identity would lose the microphone permission.
KC="$HOME/Library/Keychains/tastenweg-dev.keychain-db"
PWFILE="$ROOT/tools/signing/.keychain-password"
cd "$ROOT/App" && xcodegen generate --quiet
xcodebuild -project "$ROOT/App/Pianostride.xcodeproj" -scheme Pianostride -configuration "$CONF" \
  -derivedDataPath "$ROOT/build/DerivedData" -destination 'platform=macOS' build 2>&1 \
  | grep -E "error:|warning: .*\.swift|BUILD (SUCCEEDED|FAILED)" || true
[[ ${pipestatus[1]} -eq 0 ]] || { echo "Build failed"; exit 1; }
SRC="$ROOT/build/DerivedData/Build/Products/$CONF/Pianostride.app"
[[ -d "$SRC" ]] || { echo "Build failed"; exit 1; }
rm -rf "$ROOT/build/Pianostride.app" && ditto "$SRC" "$ROOT/build/Pianostride.app"
APP="$ROOT/build/Pianostride.app"
ENT="$ROOT/App/Pianostride/Support/Pianostride.entitlements"
if [[ -f "$KC" && -f "$PWFILE" ]]; then
  security unlock-keychain -p "$(cat "$PWFILE")" "$KC"
  ID="$(security find-identity -p codesigning "$KC" | awk '/Tastenweg Lokale Signatur/ {print $2; exit}')"
  codesign --force --sign "$ID" --keychain "$KC" --entitlements "$ENT" --timestamp=none "$APP"
else
  echo "Note: no stable identity (tools/signing/setup-signing.sh) – signing ad hoc."
  codesign --force --sign - --entitlements "$ENT" "$APP"
fi
codesign --verify --strict "$APP" 2>&1 | grep -v "^$" || true
echo "Designated requirement:"; codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /  /p'
if [[ " $* " == *" --install "* ]]; then
  # Never replace a running app: resources it loads later would belong to the new version (possible
  # crash). Someone may be practicing right now, so don't install but say so. Tastenweg is the old name.
  if pgrep -x "Pianostride|Tastenweg" >/dev/null; then
    echo "Not installed: the app is running. Please quit it and install again."
    exit 3
  fi
  mkdir -p "$HOME/Applications" && rm -rf "$HOME/Applications/Pianostride.app" && ditto "$APP" "$HOME/Applications/Pianostride.app"
  echo "Installed: ~/Applications/Pianostride.app"
fi
if [[ " $* " == *" --open "* ]]; then
  if [[ " $* " == *" --install "* ]]; then open "$HOME/Applications/Pianostride.app"; else open "$APP"; fi
fi
