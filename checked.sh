#!/usr/bin/env bash
# checked.sh build|run|test|check DIR [ODIN FLAGS...] [-- PROGRAM ARGS...]
# Runs `odin` on a copy of the package, and of every package it imports from outside the compiler, in which integer
# arithmetic and casts panic when the result does not fit. Mark intended wrapping with `// wraps: reason`. The originals
# are not touched; the copy goes to $CHECKED_OUT, or a folder in ~/.cache/odin-lint that the next run writes over.
#
# Contracts (`// requires:`, `// ensures:`, `// invariant:`) are checked in the copy too, as it runs.
#
# CHECKED_GO_ON=1 does not stop at what fails: it reports each place once and goes on. The exit status is then the program's own.
#
# checked.sh fuzz DIR [ODIN FLAGS...]
# Calls each procedure of the package that has a contract, or `// prove`, with made-up arguments that meet what it requires, and prints
# the simplest ones that break something. One that needs files, the network, other programs or the like is not called:
# FUZZ_ALLOW=files,... allows it. FUZZ_TRIES is the number of calls (5000),
# FUZZ_SECONDS the time for them (10); making a failing call simpler gets half of it. With -sanitize:address it also finds
# reads and writes outside of an argument, and of memory that was freed, where no check of Odin looks.
set -u
here="$(dirname "$(realpath "$0")")"
bin="${ODIN_LINT:-$here/build/odin-lint}"
odin="${ODIN:-odin}"
[ $# -gt 1 ] || { sed -n 2,16p "$0"; exit 2; }
[ -x "$bin" ] || { echo "checked.sh: $bin is missing, run ./build.sh" >&2; exit 2; }
[ -d "$2" ] || { echo "checked.sh: $2 is not a folder" >&2; exit 2; }
# The full path of a folder, with the symbolic links in it: the compiler keeps them too, and takes `..` from there.
folder() {
	case "$1" in /*) ;; *) cd -P . || return;; esac
	CDPATH='' cd -- "$1" && pwd
}
command="$1"; main="$(folder "$2")" || exit 2; shift 2
flags=(); collections=(); args=(); has_out=0; fuzz=(); sanitize=0
[ "$command" != fuzz ] || fuzz=("-fuzz:${FUZZ_ALLOW:-}")
while [ $# -gt 0 ]; do
	case "$1" in
	--) args=("$@"); break;;
	-collection:*)
		value="${1#-collection:}"; where="$(folder "${value#*=}")" || exit 2
		collections+=("-collection:${value%%=*}=$where");;
	-vet*|-warnings-as-errors|-strict-style) ;; # for the original, not for the copy
	-sanitize:*) sanitize=1; flags+=("$1");;
	-out:*) has_out=1; flags+=("$1");;
	*) flags+=("$1");;
	esac
	shift
done
cache="${XDG_CACHE_HOME:-$HOME/.cache}/odin-lint"
out="${CHECKED_OUT:-$cache/checked-$(basename "$main")-$(cksum <<<"$main" | cut -d' ' -f1)}"
mkdir -p "$out/odin_lint_checked" || exit 2
out="$(realpath "$out")"
if command -v flock >/dev/null; then exec 9>"$out/lock"; flock 9; fi
# Files left by an earlier run may be copies of files that are gone, so switch all of them off first.
find "$out" -name '*.odin' -print0 | while IFS= read -r -d '' old; do
	printf '#+build ignore\npackage ignored\n' >"$old"
done
cp "$here"/checked/*.odin "$out/odin_lint_checked/"
if [ "$command" = fuzz ]; then
	mkdir -p "$out/odin_lint_fuzz" "$out/odin_lint_fuzz_main" || exit 2
	cp "$here"/fuzz/*.odin "$out/odin_lint_fuzz/"
	printf 'package odin_lint_fuzz_main\n@(require) import target "checked:%s"\nimport "checked:odin_lint_fuzz"\nmain :: proc() {odin_lint_fuzz.run()}\n' \
		"${main#/}" >"$out/odin_lint_fuzz_main/main.odin"
fi
: >"$out/contracts.txt"

# Each package once, starting from the main one and following imports.
declare -A seen=()
queue=("$main")
for ((i = 0; i < ${#queue[@]}; i++)); do
	dir="${queue[i]}"
	[ -z "${seen[$dir]:-}" ] || continue
	seen[$dir]=1
	sem="$out/semantics.json"; : >"$sem"
	said="$("$odin" check "$dir" -no-entry-point -max-error-count:500 -export-semantics:json \
		-export-semantics-file:"$sem" "${collections[@]}" $(printf '%s\n' "${flags[@]}" | grep '^-define:') 2>&1)" ||
		{ echo "$said" >&2; exit 2; }
	more="$("$bin" "$sem" -checked:"$out" "${collections[@]}" "${fuzz[@]}")" ||
		{ echo "checked.sh: $bin stopped with status $? on $dir" >&2; exit 2; }
	fuzz=() # only the package itself
	while IFS= read -r found; do [ -z "$found" ] || queue+=("$found"); done <<<"$more"
done

# A contract that the compiler refuses in the copy is left out. Without it there may be errors that were hidden before.
if [ -s "$out/contracts.txt" ]; then
	for _ in 1 2 3 4 5; do
		said="$("$odin" check "$out$main" -no-entry-point -max-error-count:500 -collection:checked="$out" \
			-collection:originals=/ $(printf '%s\n' "${flags[@]}" | grep '^-define:') 2>&1)" && break
		"$bin" -uncheck:"$out" <<<"$said" || break
	done
fi

if [ "$command" = fuzz ]; then
	# For the line numbers in what a sanitizer reports.
	[ $sanitize = 0 ] || printf '%s\n' "${flags[@]}" | grep -qx -e -debug || flags+=(-debug)
	"$odin" build "$out/odin_lint_fuzz_main" -collection:checked="$out" -collection:originals=/ "${flags[@]}" \
		${FUZZ_TRIES:+-define:FUZZ_TRIES=$FUZZ_TRIES} ${FUZZ_SECONDS:+-define:FUZZ_SECONDS=$FUZZ_SECONDS} -out:"$out/fuzz" || exit 2
	runs="$(mktemp -d "$out/runs.XXXXXX")"; trap 'rm -rf "$runs"' EXIT
	# A made-up length must not take all memory.
	if [ $sanitize = 1 ]; then
		# A sanitizer sets aside far more addresses than it uses, so it has to count by itself. The made-up arguments are never freed.
		for name in ASAN_OPTIONS TSAN_OPTIONS MSAN_OPTIONS; do
			export "$name=allocator_may_return_null=1:hard_rss_limit_mb=8000:detect_leaks=0:${!name:-}"
		done
		(ulimit -c 0; exec "$out/fuzz" "$runs" </dev/null)
	else
		(ulimit -v 8000000 -c 0; exec "$out/fuzz" "$runs" </dev/null)
	fi
	exit
fi
[ "${CHECKED_GO_ON:-0}" = 0 ] || flags+=("-define:CHECKED_GO_ON=true")
[ $has_out = 1 ] || [ "$command" = check ] || flags+=("-out:$out/program")
"$odin" "$command" "$out$main" -collection:checked="$out" -collection:originals=/ "${flags[@]}" "${args[@]}"
