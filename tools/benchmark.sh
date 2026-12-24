#!/bin/zsh
# Benchmark of the key recognition: runs diag-mistakes over all diagnostic exports and shows the
# overall score (five metrics, weighted average; goal 0.999). See docs/BENCHMARK.md.
# Two variants are measured side by side: "App (version 6)" and "App + sound templates" (real
# VerifiedExpectationFilter with the verdicts of the sound template matching; the sound templates come
# from the first export with the subfolder "Klangvorlagen").
#
# Usage: tools/benchmark.sh [further options for diag-mistakes]
#   e.g. --variant "templates sure 0.88/0.06:templates,sure=0.88/0.06" for another variant in the same run
#   PIANOSTRIDE_TEST_RESULTS=<folder>  folder with the exports (default: Testergebnisse/ in the main folder
#                                      of the repo – also from within a worktree, because the recordings
#                                      are ignored by git and exist only there).
# Full report: build/benchmark/<date-time>.md (build/ is ignored by git).
# Section "Overall Score": stdout. Progress: stderr.
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
# Main folder of the repo: parent of the common .git folder (in a worktree this is not $REPO).
COMMON=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
MAIN=${COMMON:+$(dirname "$COMMON")}
RESULTS=${PIANOSTRIDE_TEST_RESULTS:-${MAIN:-$REPO}/Testergebnisse}
[[ -d "$RESULTS" ]] || { print -u2 "Folder with test results not found: $RESULTS"; exit 1; }

# Exports: folders with a reference.json, also nested. "Klangvorlagen" (sound templates) are subfolders of
# an export, not exports of their own. Newest first (date in the folder name): the first export gives the
# settings of the chain and is preferred for the clips of the test sequences.
typeset -a EXPORTS
while IFS= read -r line; do
    EXPORTS+=("${line#*$'\t'}")
done < <(find "$RESULTS" -name reference.json -not -path '*/Klangvorlagen/*' -print 2>/dev/null | while IFS= read -r ref; do
    dir=$(dirname "$ref")
    stamp=$(basename "$dir" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}(-[0-9]{2})?' | head -1)
    print -r -- "${stamp:-0000}"$'\t'"$dir"
done | sort -r)
(( ${#EXPORTS} > 0 )) || { print -u2 "No exports (folders with a reference.json) in $RESULTS"; exit 1; }
print -u2 "Exports (${#EXPORTS}):"
for e in "${EXPORTS[@]}"; do print -u2 "  $e"; done

cd "$REPO/tools/diag-eval" || exit 1
swift build -c release --product diag-mistakes 2>&1 | grep -E "error|Build complete" >&2
BIN="$(swift build -c release --show-bin-path)/diag-mistakes"
[[ -x "$BIN" ]] || { print -u2 "Build failed: $BIN is missing"; exit 1; }

OUT="$REPO/build/benchmark"
mkdir -p "$OUT"
REPORT="$OUT/$(date +%Y-%m-%d_%H-%M-%S).md"
"$BIN" "${EXPORTS[@]}" --only-app "$@" > "$REPORT" || { print -u2 "diag-mistakes failed (report: $REPORT)"; exit 1; }

# Section "Overall Score" of the report (up to the next heading).
awk '/^## Overall Score/ { on = 1 } on && /^## / && !/^## Overall Score/ { exit } on { print }' "$REPORT"
print -u2 "Full report: $REPORT"
