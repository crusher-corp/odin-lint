#!/usr/bin/env bash
# rules.sh [RULE...]: runs each rule on tests/rules/RULE.odin. The lines it reports must be exactly the lines
# marked `// want`. tests/rules/RULE_PART.odin belongs to RULE too, and so does the package in a folder RULE_PART. Needs build/odin-lint, see build.sh.
set -u
cd "$(dirname "$(realpath "$0")")/.."
[ $# -gt 0 ] || set -- $(basename -s .odin tests/rules/*.odin | cut -d_ -f1 | sort -u)
bad=0
for rule in "$@"; do
	[ -f "tests/rules/$rule.odin" ] || { echo "FAIL $rule: no such rule test"; bad=1; }
done
for case_file in $(for rule in "$@"; do ls "tests/rules/$rule.odin" "tests/rules/$rule"_*.odin 2>/dev/null; ls -d "tests/rules/$rule"_*/ 2>/dev/null; done); do
	part="$(basename -s .odin "$case_file")"; rule="${part%%_*}"
	got="$(LINT_ARGS="-rules:$rule" ./lint.sh "$case_file")"; rc=$?
	if [ "$rc" -gt 1 ]; then echo "FAIL $part: could not run"; bad=1; continue; fi
	want="$(grep -rHnE '// want( |$)' "$case_file" | sed -E 's/^([^:]*\/)?([^:]*:[0-9]+):.*/\2/' | sort -u)"
	lines="$(sed -E 's/^([^:]*\/)?([^:]*:[0-9]+):.*/\2/' <<<"$got" | sort -u)"
	if [ "$want" = "$lines" ]; then
		echo "ok   $part: $(wc -l <<<"$want") bugs found, nothing else reported"
	else
		bad=1; echo "FAIL $part (< missed, > not a bug):"; diff <(echo "$want") <(echo "$lines") | grep '^[<>]'; echo "$got"
	fi
done
exit $bad
