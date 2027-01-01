#!/usr/bin/env bash
# tools.sh DIR: puts the Odin and z3 releases that the tests are run with in DIR/odin and DIR/z3, as CI does.
# Linux x86-64. Needs curl, tar and unzip, and for this z3 build glibc 2.43 (Ubuntu 26.04) or later.
# Odin also needs clang to link what it builds.
set -euo pipefail
[ $# = 1 ] || { sed -n 2,4p "$0"; exit 2; }
mkdir -p "$1/odin" "$1/z3"
cd "$1"

# get URL SHA256 downloads the file at URL, unless it is here already, and checks it.
get() {
	local file=${1##*/}
	[ -f "$file" ] || { curl -fsSL --retry 3 --max-time 300 -o "$file.part" "$1" && mv "$file.part" "$file"; }
	echo "$2  $file" | sha256sum -c --quiet
}
odin="odin-linux-amd64-dev-2026-12.tar.gz"
z3="z3-5.5.0-x64-glibc-2.43"
get "https://github.com/odin-lang/Odin/releases/download/dev-2026-12/$odin" \
	ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01
get "https://github.com/Z3Prover/z3/releases/download/z3-5.5.0/$z3.zip" \
	fad139a681b8cbf5bb3a26e910238235b4a7a6e4dff592e76dc15321f128740e
tar -xzf "$odin" -C odin --strip-components=1
unzip -qo "$z3.zip"
cp -R "$z3/." z3/
