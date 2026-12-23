#!/usr/bin/env bash
# Check that every library godot_synth.gdextension names is in the merged package.
#
# Usage:  bash tests/check_package.sh <release zip | unpacked package | addon folder>
# Only a package merged from all platforms passes: a local build has one platform.
set -euo pipefail

fail() {
	echo "check package: FAIL: $*"
	exit 1
}

[ $# -eq 1 ] || fail "usage: bash tests/check_package.sh <release zip | unpacked package | addon folder>"
root=$1
if [ -f "$root" ]; then
	command -v unzip >/dev/null || fail "'unzip' not found"
	unpacked=$(mktemp -d)
	trap 'rm -rf "$unpacked"' EXIT
	timeout 120 unzip -q "$root" -d "$unpacked" || fail "cannot unpack $root"
	root=$unpacked
fi
[ -f "$root/godot_synth.gdextension" ] || root=$root/addons/godot_synth
manifest=$root/godot_synth.gdextension
[ -f "$manifest" ] || fail "no godot_synth.gdextension in $1"

# The paths of the [libraries] section.
libraries=$(sed -n '/^\[libraries\]/,/^\[icons\]/s/^[^;=]*=[[:space:]]*"res:\/\/addons\/godot_synth\/\([^"]*\)".*/\1/p' "$manifest")
[ -n "$libraries" ] || fail "found no library in $manifest"

count=0
missing=0
while IFS= read -r library; do
	count=$((count + 1))
	if [ ! -s "$root/$library" ]; then
		echo "check package: missing or empty: addons/godot_synth/$library"
		missing=$((missing + 1))
	fi
done <<<"$libraries"
[ "$missing" -eq 0 ] || fail "$missing of $count libraries are not in the package"
echo "check package: all $count libraries are in the package"
