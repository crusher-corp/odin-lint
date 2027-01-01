#!/usr/bin/env bash
# Builds tests/contracts with checked.sh and runs each case in it: "holds" must finish in silence, and every other must
# stop at the contract after `// breaks:`, with the line that contract is on.
set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
exe="$repo/build/contract_cases"
main="$repo/tests/contracts/main.odin"
built=$("$repo/checked.sh" build "$repo/tests/contracts" -out:"$exe" -thread-count:4 2>&1) || { echo "$built"; exit 2; }

bad=0
result() {
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "BAD  $1"; echo "     want $2"; echo "     got  $3"; bad=1; fi
}
result "every contract is checked" "" "$(grep 'not checked' <<<"$built")"
left=$("$repo/checked.sh" check "$repo/tests/prove/refused" -no-entry-point 2>&1 | sed -n 's/.*(\([0-9]*\)) not checked: .*/\1/p' | sort -n | tr '\n' ' ')
result "what cannot be read is named" "5 6 10 16 16 " "$left"
said=$("$exe" holds 2>&1); result holds "0 " "$? $said"
while IFS=$'\t' read -r name want; do
	said=$( { "$exe" "$name" 2>&1; } 2>/dev/null )
	line=${said#"$main("}; line=${line%%)*}
	result "$name" "$main($line) $want" "$said"
	case "$want" in
	*"(invariant of "*) written="proc(" ;; # the line of the procedure, which has none of its own
	*) written="// $(tr '[:upper:]' '[:lower:]' <<<"${want%%:*}"):${want#*:}" ;;
	esac
	sed -n "${line}p" "$main" 2>/dev/null | grep -qF -- "$written" || { echo "BAD  $name: wrong line $line"; bad=1; }
done < <(sed -n 's/^\tcase "\(.*\)": \/\/ breaks: \(.*\)$/\1\t\2/p' "$main")

# A file with very many procedures, such as the bindings of an engine, must not need memory for lines times procedures.
many="$repo/build/many_procedures"; mkdir -p "$many"
{
	echo 'package many_procedures'
	for ((i = 0; i < 16000; i++)); do printf '\n// requires: a > 0\np%d :: proc(a: int) {}\n' "$i"; done
} >"$many/many.odin"
said=$(ulimit -v 4000000; "$repo/checked.sh" check "$many" -no-entry-point 2>&1 | grep -v '^checked: ')
result "many procedures in one file" "" "$said"
exit $bad
