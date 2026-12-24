#!/bin/zsh
# Renders screenshots of all areas (light and dark) using the app's snapshot mode.
# Uses a developer copy WITHOUT the sandbox (so that it may write to the target folder).
# Usage: tools/snapshot-ui.sh <target folder>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?Please give a target folder}"
SRC="$ROOT/build/DerivedData/Build/Products/Debug/Pianostride.app"
[[ -d "$SRC" ]] || { echo "Build first: tools/build-app.sh Debug"; exit 1; }
SNAP="$ROOT/build/Pianostride-Snapshot.app"
rm -rf "$SNAP" && ditto "$SRC" "$SNAP"
cat > "$ROOT/build/snapshot.entitlements" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict></dict></plist>
PL
codesign --force --sign - --entitlements "$ROOT/build/snapshot.entitlements" "$SNAP" 2>/dev/null
mkdir -p "$OUT/light" "$OUT/dark"
"$SNAP/Contents/MacOS/Pianostride" --snapshot "$OUT/light" --light >/dev/null 2>&1 || true
"$SNAP/Contents/MacOS/Pianostride" --snapshot "$OUT/dark" --dark >/dev/null 2>&1 || true
ls "$OUT/light" "$OUT/dark"
