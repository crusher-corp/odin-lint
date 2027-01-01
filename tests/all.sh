#!/usr/bin/env bash
# all.sh: runs every test suite, as many at once as there are cores, at most 4 (or JOBS). It prints the seconds of each,
# and the log of each that fails. Needs build/odin-lint, see build.sh, and what the suites need: git, jq, z3, rustc.
# Where CI is set, a suite that skips something because a tool is missing fails.
set -u
cd "$(dirname "$(realpath "$0")")/.." || exit 2
[ -x build/odin-lint ] || { echo "all.sh: build/odin-lint is missing, run ./build.sh" >&2; exit 2; }
# The longest first.
suites=(bugs prove fuzz hook explain rules contracts rust checked shell_hook strict explain_hook)
for file in tests/*.sh; do
	name=$(basename "$file" .sh)
	case " ${suites[*]} all tools " in *" $name "*) ;; *) echo "all.sh: $file is not in the list of suites" >&2; exit 2 ;; esac
done
jobs=${JOBS:-$(nproc)}
[ -n "${JOBS:-}" ] || [ "$jobs" -le 4 ] || jobs=4
mkdir -p build/logs

one() {
	local start=$SECONDS rc=0 mark=ok
	timeout 600 bash "tests/$1.sh" >"build/logs/$1.log" 2>&1 || rc=$?
	if [ "$rc" != 0 ]; then
		mark=FAIL
	elif grep -q '^skip' "build/logs/$1.log"; then
		mark=skip
		[ -z "${CI:-}" ] || mark=FAIL
	fi
	echo "$mark" >"build/logs/$1.mark"
	printf '%-4s %-12s exit %-3s %4ss\n' "$mark" "$1" "$rc" $((SECONDS - start))
}
export -f one
for name in "${suites[@]}"; do
	echo FAIL >"build/logs/$name.mark" # stays when a suite is killed or never starts
done
start=$SECONDS
printf '%s\n' "${suites[@]}" | xargs -P "$jobs" -I{} bash -c 'one {}'

failed=()
for name in "${suites[@]}"; do
	[ "$(cat "build/logs/$name.mark")" != FAIL ] || failed+=("$name")
done
for name in "${failed[@]}"; do
	printf '\n===== %s: build/logs/%s.log =====\n' "$name" "$name"
	cat "build/logs/$name.log"
done
printf '\n%s suites in %ss, %s failed%s\n' "${#suites[@]}" $((SECONDS - start)) "${#failed[@]}" "${failed[*]:+: ${failed[*]}}"
[ ${#failed[@]} = 0 ]
