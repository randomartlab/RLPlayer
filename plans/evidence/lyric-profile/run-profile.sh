#!/usr/bin/env bash
set -euo pipefail
umask 077
stage="$(cd "$(dirname "$0")" && pwd)"
slot="${1:?baseline or candidate}"
lines="${2:?100, 1000, or 5000}"
round="${3:?round label}"
case "$slot" in baseline|candidate) ;; *) exit 2;; esac
case "$lines" in 100|1000|5000) ;; *) exit 2;; esac
[[ "$round" =~ ^[a-zA-Z0-9_-]+$ ]] || exit 2
results="$stage/results"
mkdir -p "$results"
prefix="$results/$slot-$lines-$round"
app="$stage/$slot/build/macos/Build/Products/Profile/lyric_profile.app"
exe="$app/Contents/MacOS/lyric_profile"
[[ -x "$exe" ]] || { echo "Missing profile executable: $exe" >&2; exit 2; }
actual=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
expected="$(cat "$stage/org").$slot.lyricProfile"
[[ "$actual" == "$expected" ]] || { echo 'Unexpected bundle identity; not launching.' >&2; exit 2; }
LYRIC_AUTO=1 LYRIC_LINES="$lines" /usr/bin/perl -e 'alarm shift; exec @ARGV' "${LYRIC_TIMEOUT:-35}" "$exe" > "$prefix.log" 2>&1 || {
  rc=$?; printf 'Fixture exit %s; log %s.log\n' "$rc" "$prefix" >&2; tail -15 "$prefix.log" >&2; exit "$rc";
}
awk '/^LYRIC_FIXTURE / {sub(/^LYRIC_FIXTURE /, ""); print}' "$prefix.log" > "$prefix.jsonl"
[[ $(wc -l < "$prefix.jsonl") -eq 2 ]] || { echo 'Expected mount and seek evidence' >&2; exit 1; }
cat "$prefix.jsonl"
