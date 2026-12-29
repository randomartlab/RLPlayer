#!/usr/bin/env bash
set -euo pipefail
source_lock="${1:?source lockfile}"
fixture_lock="${2:?fixture lockfile}"
# Compare resolved packages only; unrelated entries can disappear. Match
# versions, source, and locked hosted hashes without printing their values.
awk '
  /^  [a-zA-Z0-9_]+:$/ { package=$1; sub(/:$/, "", package) }
  package && ($1=="version:" || $1=="source:" || $1=="sha256:") {
    key=package SUBSEP $1
    if (FILENAME==ARGV[1]) locked[key]=$2
    else if (!(key in locked) || locked[key] != $2) { print "Pin mismatch: " package " " $1 > "/dev/stderr"; bad=1 }
  }
  END { exit bad }
' "$source_lock" "$fixture_lock"
