#!/usr/bin/env bash
# Measures what notices the Rust twin of each case in tests/hard, and compares it with the "// caught:" line at the
# top of the file, as tests/bugs.sh does for the Odin side. Skipped where there is no rustc.
#
#   compile  the compiler refuses it
#   run      a debug build stops by itself
#   hangs    it never ends
#   none     nothing notices
#   never    the case cannot be written in Rust: the file holds no code, so nothing is run
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
export work="$repo/build/rust"
if ! command -v rustc >/dev/null; then
	echo "skipped: no rustc"
	exit 0
fi
mkdir -p "$work"

one() {
	local name want got=none rc=0 mark=ok
	name=$(basename "$1" .rs)
	want=$(sed -n '1s|^// caught: ||p' "$1")
	if [ "$want" = never ]; then
		got=never
	elif ! rustc --edition 2024 -Cdebug-assertions -o "$work/$name" "$1" >"$work/$name.log" 2>&1; then
		got=compile
	else
		timeout 5 "$work/$name" >>"$work/$name.log" 2>&1 || rc=$?
		case $rc in 0) ;; 124) got=hangs ;; *) got=run ;; esac
	fi
	[ "$got" = "$want" ] || mark=WRONG
	printf '%-7s %-7s %-5s %s\n' "$got" "$want" "$mark" "$name"
}
export -f one

printf '%-7s %-7s\n' got want
printf '%s\n' "$repo"/tests/hard/*.rs | xargs -P 4 -I{} bash -c 'one {}' | sort | tee "$work/result"
! grep -q WRONG "$work/result"
