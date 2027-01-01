#!/usr/bin/env bash
# prove.sh: runs the prover on tests/prove. In `holds` every procedure must be proved. In `wrong` the lines reported must
# be exactly those marked `// want`, and in `refused` exactly those that it says it cannot prove.
# In `callers`, `-prove:all` must also say of every call what is marked `// call:` there, and give the `requires` or the
# `prove` that is marked after it, or none.
# Needs build/odin-lint, see build.sh, and z3 (or Z3, its path).
set -u
cd "$(dirname "$(realpath "$0")")/.."
check() {
	local package="$1" folder="$PWD/tests/prove/$1" got rc want lines
	got="$(LINT_ARGS=-prove ./lint.sh "$folder")"; rc=$?
	if [ "$rc" -gt 1 ]; then echo "FAIL $package: could not run"; echo "$got"; return 1; fi
	want="$(grep -rHnE --include='*.odin' '// want( |$)' "$folder" | cut -d: -f1,2 | sed 's:.*/::' | sort -t: -k1,1 -k2,2n)"
	lines="$(sed -nE 's:^([^:]*/)?([^/:]*\:[0-9]+)\:.*:\2:p' <<<"$got" | sort -t: -k1,1 -k2,2n -u)"
	if [ "$want" = "$lines" ]; then
		echo "ok   $package: $(grep -c . <<<"$want") places reported, nothing else"
	else
		echo "FAIL $package (< missed, > not expected):"; diff <(echo "$want") <(echo "$lines") | grep '^[<>]'; echo "$got"
		return 1
	fi
}
listing() {
	local folder="$PWD/tests/prove/callers" got want lines
	got="$(LINT_ARGS=-prove:all ./lint.sh "$folder")"
	want="$(sed -nE '/\/\/ call: /{=;s:.*// call\: ([a-z]+)( // (.*))?$:\1 \3:;s: $::;p}' "$folder/callers.odin" | paste -d' ' - - | sort -n)"
	lines="$(sed -nE 's:^.*/callers\.odin\:([0-9]+)\: .* calls `[^`]*`\: (shown|broken|not decided)(.*)$:\1 \2\3:p' <<<"$got" |
		sed -E 's: not decided: open:;s:^([0-9]+ open).*would show it\: // :\1 :;/^[0-9]+ open (requires|prove)/!s:^([0-9]+ [a-z]+).*:\1:' | sort -n -u)"
	if [ "$want" = "$lines" ]; then
		echo "ok   callers, listed: $(grep -c . <<<"$want") calls"
	else
		echo "FAIL callers, listed (< marked, > listed):"; diff <(echo "$want") <(echo "$lines") | grep '^[<>]'
		return 1
	fi
}
jobs=()
listing & jobs+=($!)
for folder in tests/prove/*/; do check "$(basename "$folder")" & jobs+=($!); done
bad=0
for job in "${jobs[@]}"; do wait "$job" || bad=1; done
exit $bad
