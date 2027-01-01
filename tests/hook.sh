#!/usr/bin/env bash
# Tests integrations/claude-code/odin-check.sh, or the hook named by HOOK. Type checks only, builds nothing.
# Needs build/odin-lint, see build.sh.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
hook="${HOOK:-$repo/integrations/claude-code/odin-check.sh}"
work="$repo/build/hook"
mkdir -p "$work"
work="$(mktemp -d "$work/run.XXXXXX")" # git-ignored, and a few small files a run
failed=0

# expect NAME WANT TEXT FILE: WANT is silent, block or note; TEXT must be in the output.
expect() {
	local out got=silent
	out=$(jq -n --arg f "$4" '{tool_input: {file_path: $f}}' | bash "$hook")
	if [ -n "$out" ]; then
		got=$(jq -r 'if .decision == "block" then "block" elif .systemMessage then "note" else "other" end' <<<"$out")
	fi
	if [ "$got" = "$2" ] && [[ "$out" == *"$3"* ]]; then
		echo "ok    $1"
	else
		echo "FAIL  $1: wanted $2 '$3', got $got: $out"
		failed=1
	fi
}

# project NAME makes a committed one-file package with an old shadowing fault on line 6.
project() {
	mkdir -p "$work/$1"
	cat >"$work/$1/a.odin" <<'ODIN'
package a

old :: proc() -> int {
	n := 1
	if n == 1 {
		n := 2
		return n
	}
	return n
}
ODIN
	git -C "$work/$1" init -q
	git -C "$work/$1" add .
	git -C "$work/$1" -c user.name=t -c user.email=t@example.invalid commit -qm start
}

# fake NAME BODY makes a stand-in compiler whose `root` is $work/toolchain.
fake() {
	mkdir -p "$work/toolchain"
	printf '#!/usr/bin/env bash\n[ "$1" = root ] && { echo "%s"; exit 0; }\n%s\n' "$work/toolchain" "$2" >"$work/$1"
	chmod +x "$work/$1"
}

project old
expect "old fault on an untouched line" silent "" "$work/old/a.odin"

project touched
sed -i 's/n := 2/n := 3/' "$work/touched/a.odin"
expect "fault on a changed line" block "a.odin:6:3: Declaration of 'n' shadows" "$work/touched/a.odin"

project new
sed 's/old ::/new_proc ::/' "$work/new/a.odin" >"$work/new/b.odin"
expect "untracked file is checked in full" block "b.odin:6:3:" "$work/new/b.odin"

project caller
printf 'package a\n\nuse :: proc() -> int {\n\treturn old(5)\n}\n' >"$work/caller/b.odin"
expect "compile error in another file" block "b.odin:4:" "$work/caller/a.odin"

expect "help comes with a compile error" block "help: b.odin:4: old :: proc() -> int" "$work/caller/a.odin"
ODIN_LINT="$work/none" expect "compile error without the checker" block "b.odin:4:" "$work/caller/a.odin"

project coll
mkdir -p "$work/coll/lib/thing"
printf 'package thing\n\nX :: 1\n' >"$work/coll/lib/thing/thing.odin"
printf 'package a\n\nimport "mine:thing"\n\nY :: thing.X\n' >"$work/coll/b.odin"
expect "collection not listed" note "missing from ols.json" "$work/coll/b.odin"
echo '{"collections": [{"name": "mine", "path": "lib"}]}' >"$work/coll/ols.json"
expect "collection from ols.json" silent "" "$work/coll/b.odin"

project found
mkdir -p "$work/found/wire/codec" "$work/found/wire/bits" "$work/found/app"
printf 'package bits\n\nX :: 1\n' >"$work/found/wire/bits/bits.odin"
printf 'package codec\n\nimport "wire:bits"\nimport "top:app"\n\nX :: bits.X\nZ :: app.Z\n' >"$work/found/wire/codec/codec.odin"
printf 'package app\n\nZ :: 1\n' >"$work/found/app/app.odin"
printf 'package a\n\nimport "wire:codec"\n\nY :: codec.X\n' >"$work/found/b.odin"
expect "collections found by their folders" silent "" "$work/found/b.odin"
printf 'package a\n\nimport "wire:codec"\n\nY :: codec.Q\n' >"$work/found/b.odin"
expect "error behind a found collection" block "b.odin:5:" "$work/found/b.odin"

project programs
printf 'package a\n\nmain :: proc() {}\n' >"$work/programs/b.odin"
printf 'package a\n\nmain :: proc() {}\n' >"$work/programs/c.odin"
expect "folder of standalone programs" silent "" "$work/programs/c.odin"
printf 'package other\n\nmain :: proc() {\n\tx: int = "no"\n}\n' >"$work/programs/c.odin"
expect "fault in a standalone program" block "c.odin:4:" "$work/programs/c.odin"

fake broken "echo '{\"error_count\":1,\"errors\":[{\"type\":\"error\",\"pos\":{\"file\":\"$work/toolchain/x.odin\",\"line\":1,\"column\":1},\"msgs\":[\"bad\"]}]}' >&2; exit 1"
ODIN="$work/broken" expect "error only in Odin's own code" note "own packages" "$work/old/a.odin"
fake slow "sleep 5"
ODIN="$work/slow" ODIN_CHECK_TIMEOUT=1 expect "check too slow" note "timed out" "$work/old/a.odin"
fake crash "echo boom >&2; exit 3"
ODIN="$work/crash" expect "compiler crash" note "boom" "$work/old/a.odin"

project freed
cat >"$work/freed/b.odin" <<'ODIN'
package a

late :: proc() -> int {
	p := new(int)
	free(p)
	return p^
}
ODIN
expect "used after free" block "b.odin:6:9: [freed]" "$work/freed/b.odin"
ODIN_LINT="$work/none" expect "checker not built" note "build.sh" "$work/freed/b.odin"
git -C "$work/freed" add .
git -C "$work/freed" -c user.name=t -c user.email=t@example.invalid commit -qm freed
echo "// more" >>"$work/freed/b.odin"
expect "old use after free on an untouched line" silent "" "$work/freed/b.odin"

project proved
half() {
	printf 'package a\n\n// requires: x >= 0\n// ensures: result <= x\nhalf :: proc(x: int) -> int {\n\treturn x / %s\n}\n' "$1" >"$work/proved/b.odin"
}
solver="${Z3:-$repo/build/z3/bin/z3}"
solver="$(command -v "$solver" || command -v z3 || true)"
if [ -n "$solver" ]; then
	export Z3="$solver"
	half 2
	expect "contract holds" silent "" "$work/proved/b.odin"
	half 0
	expect "contract does not hold" block "b.odin:6:" "$work/proved/b.odin"
	half "(x - 5)"
	expect "contract holds for some only" block "for example with x = 5" "$work/proved/b.odin"
	expect "contract broken in another file" block "b.odin:6:" "$work/proved/a.odin"
	printf '// requires: x > 2\n// ensures: result == x\nbig :: proc(x: int) -> int {\n\treturn x\n}\n\nuse :: proc() -> int {\n\treturn big(1)\n}\n' >"$work/proved/part"
	{ half 2; cat "$work/proved/b.odin" "$work/proved/part"; } >"$work/proved/c.new"
	mv "$work/proved/c.new" "$work/proved/b.odin"
	expect "caller without a contract breaks a requirement" block 'needs `x > 2`' "$work/proved/b.odin"
	# A solver that only hangs for callers. A promise gets more steps than they do, so both procedures have one.
	fake patient "grep -q 'rlimit 2000000' \"\${@: -1}\" && ! grep -q 'rlimit 30000000' \"\${@: -1}\" && sleep 10; exec $solver \"\$@\""
	{ half 4; cat "$work/proved/b.odin" "$work/proved/part"; } >"$work/proved/c.new"
	mv "$work/proved/c.new" "$work/proved/b.odin"
	Z3="$work/patient" ODIN_PROVE_TIMEOUT=5 expect "callers too slow, contracts hold" note "proved 2 of 2" "$work/proved/b.odin"
	{ half "(x - 6)"; cat "$work/proved/b.odin" "$work/proved/part"; } >"$work/proved/c.new"
	mv "$work/proved/c.new" "$work/proved/b.odin"
	Z3="$work/patient" ODIN_PROVE_TIMEOUT=5 expect "callers too slow, contract broken" block "for example with x = 6" "$work/proved/b.odin"
	fake sleeper "sleep 5"
	half 3
	Z3="$work/sleeper" ODIN_PROVE_TIMEOUT=1 expect "proof too slow" note "within 1 seconds" "$work/proved/b.odin"
else
	echo "skip  proofs: no z3"
fi
half 2
Z3="$work/none" expect "no solver" note "no z3" "$work/proved/b.odin"

project needs
printf 'package a\n\n// needs: nothing\nstep :: proc() -> int {\n\treturn below()\n}\n' >"$work/needs/a.odin"
printf 'package a\n\nbelow :: proc() -> int {\n\treturn 1\n}\n' >"$work/needs/b.odin"
git -C "$work/needs" add .
git -C "$work/needs" -c user.name=t -c user.email=t@example.invalid commit -qm needs
expect "need that holds" silent "" "$work/needs/a.odin"
printf 'package a\n\nimport "core:os"\n\nbelow :: proc() -> int {\n\treturn os.exists("x") ? 1 : 0\n}\n' >"$work/needs/b.odin"
expect "need broken from another file" block "a.odin:5:" "$work/needs/b.odin"
printf 'package a\n\n// never: files\nstep :: proc() -> int {\n\treturn below()\n}\n' >"$work/needs/a.odin"
expect "never broken from another file" block "a.odin:5:" "$work/needs/b.odin"

project race
printf 'package a\n\nimport "core:thread"\n\nmain :: proc() {\n\tt := thread.create_and_start(work)\n\ttotal += 1\n\tthread.destroy(t)\n}\n' >"$work/race/a.odin"
printf 'package a\n\ntotal: int\n\nwork :: proc() {\n}\n' >"$work/race/b.odin"
git -C "$work/race" add .
git -C "$work/race" -c user.name=t -c user.email=t@example.invalid commit -qm race
expect "thread that shares nothing" silent "" "$work/race/b.odin"
printf 'package a\n\ntotal: int\n\nwork :: proc() {\n\ttotal += 1\n}\n' >"$work/race/b.odin"
expect "race with another file" block "a.odin:7:" "$work/race/b.odin"
git -C "$work/race" -c user.name=t -c user.email=t@example.invalid commit -qam "an old race"
printf '// A comment.\n' >>"$work/race/b.odin"
expect "old race left alone" silent "" "$work/race/b.odin"

echo "text" >"$work/x.md"
expect "not an Odin file" silent "" "$work/x.md"
expect "file is gone" silent "" "$work/gone.odin"
exit "$failed"
