#!/bin/zsh
# Runs the tests of the PianostrideKit package and shows only errors and test results.
# Usage: tools/kit-test.sh [Filter] [debug|release]
cd "$(dirname "$0")/../Packages/PianostrideKit" || exit 1
FILTER=${1:-}
CONF=${2:-debug}
ARGS=(-c "$CONF")
[[ -n "$FILTER" ]] && ARGS+=(--filter "$FILTER")
# `swift test` rewrites Package.resolved without the app's dependencies (swift-sheet-music); the Xcode
# build writes them back. So that the file doesn't flip back and forth, the checked-in (Xcode) version
# is authoritative and is restored after the test run.
RESOLVED_BACKUP=$(mktemp)
cp Package.resolved "$RESOLVED_BACKUP" 2>/dev/null
trap 'cp "$RESOLVED_BACKUP" Package.resolved 2>/dev/null; rm -f "$RESOLVED_BACKUP"' EXIT
swift test "${ARGS[@]}" 2>&1 | grep -E "error:|warning: unre|✘|✔ Test run|✘ Test run|Expectation failed|RECOGNITION|^\|" | grep -v "Command line" | sed -E 's/\x1b\[[0-9;]*m//g' | head -${LINES_MAX:-80}
