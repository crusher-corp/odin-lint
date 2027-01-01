#!/usr/bin/env bash
# What `checked.sh fuzz` says about tests/fuzz must be what stands after `// prints:` there. In the corpus of the prover
# it must find nothing wrong with what holds, and most of what is planted.
set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
out="$repo/build/fuzz_test"
export FUZZ_SECONDS=120 # the number of calls ends each step, so a busy machine finds the same
mkdir -p "$out"
fuzz() { CHECKED_OUT="$out/$1" "$repo/checked.sh" fuzz "$repo/tests/$2" >"$out/$1.txt" 2>&1; }
fuzz cases fuzz & fuzz holds prove/holds & fuzz wrong prove/wrong & wait

bad=0
result() { if [ "$2" = 1 ]; then echo "ok   $1"; else echo "BAD  $1"; bad=1; fi; }
main="$repo/tests/fuzz/main.odin"
while IFS=$'\t' read -r line name want; do
	# One line for each: "FILE(LINE) NAME fails:" has the call on the next.
	said=$(grep -A1 -F "$main($line) $name" "$out/cases.txt" | tr -d '\n\t')
	case "$want" in
	"fails: "*) want="$main($line) $name fails:${want#fails: }"; said=${said%%"$main($line) Ensures"*} ;;
	*) want="$main($line) $name: $want"; said=${said:0:${#want}} ;;
	esac
	result "$name" "$([ "$said" = "$want" ] && echo 1)"
	[ "$said" = "$want" ] || printf '     want %s\n     got  %s\n' "$want" "$said"
done < <(awk '/^\/\/ prints: /{want = substr($0, 12)} /^[a-z_]+ :: proc/ && want {print FNR "\t" $1 "\t" want; want = ""}' "$main")

count() { sed -n 's/^fuzz: called \([0-9]*\) of .*, \([0-9]*\) failed$/\'"$2"'/p' "$out/$1.txt"; }
called=$(count holds 1); failed=$(count holds 2); found=$(count wrong 2)
result "holds: ${called:-none} called, ${failed:-?} failed" "$([ "${called:-0}" -ge 140 ] && [ "$failed" = 0 ] && echo 1)"
result "wrong: ${found:-none} found" "$([ "${found:-0}" -ge 90 ] && echo 1)"
[ $bad = 0 ] && rm -rf "$out"
exit $bad
