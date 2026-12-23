#!/usr/bin/env bash
# Runs tools/bench.gd against the debug or the release library.
# Usage, from the repository root:  bash tools/bench.sh debug|release [bench.gd arguments]
# PROCESSES sets the processes per row (default 3).
# The editor binary only loads debug libraries, so the release run uses a copy of
# the project in a temporary folder with the release library under the debug name.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT_BIN:?set GODOT_BIN to the Godot 4.7 editor binary}"
build="${1:-debug}"
[ $# -gt 0 ] && shift

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -r project "$work/project"
mkdir "$work/tools"
cp tools/bench.gd "$work/tools/"
if [ "$build" = release ]; then
	bin="$work/project/addons/godot_synth/bin"
	for release in "$bin"/*.release.*; do
		[ -e "$release" ] || { echo "no release library: build target=template_release first" >&2; exit 1; }
		cp "$release" "${release/.release./.debug.}"
	done
elif [ "$build" != debug ]; then
	echo "usage: bash tools/bench.sh debug|release [--only <text>] [--runs <n>] [--seconds <s>]" >&2
	exit 2
fi

"$GODOT" --headless --path "$work/project" --import >/dev/null 2>&1 || true
bench() {
	"$GODOT" --headless --audio-driver Dummy --path "$work/project" -s ../tools/bench.gd -- "$@"
}
bench --list "$@" | sed -n 's/^CASE //p' >"$work/cases"
[ -s "$work/cases" ] || { echo "no benchmark row matches" >&2; exit 1; }
# Every row in its own processes, and the lowest time of them: on many machines a
# whole process runs fast or slow. The engine's own messages are left out.
while IFS= read -r name; do
	for _ in $(seq "${PROCESSES:-3}"); do
		bench "$@" --case "$name" </dev/null | grep '^BENCH '
	done | awk 'NR == 1 || $(NF - 1) + 0 < best { best = $(NF - 1) + 0; line = $0 } END { print line }'
done <"$work/cases"
