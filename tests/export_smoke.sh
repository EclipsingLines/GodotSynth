#!/usr/bin/env bash
# Export a game that uses the packaged addon, and run it.
#
# Usage:  bash tests/export_smoke.sh <addon folder>
# The folder is addons/godot_synth as a user gets it (from a release zip, or
# project/addons/godot_synth after building both Linux libraries).
#
# The script makes an empty project in a temporary directory, adds the addon and the game
# in tests/export_smoke/, exports it in two modes (all resources, and only the main scene
# with its dependencies) with the release and the debug template, and runs each of the four
# results headless twice: all checks, then a quit in the middle of the music. Exit 0 only
# when every run passes and prints no error or warning beyond the lines listed below.
# Linux x86_64 only.
#
#   GODOT_BIN        Godot 4.7 editor binary (default: godot on PATH)
#   GODOT_TEMPLATES  folder with linux_release.x86_64 and linux_debug.x86_64
#                    (default: ~/.local/share/godot/export_templates/4.7.stable)
set -euo pipefail

# The one line that does not fail a run, and only the run that quits in the middle of the music:
# Godot leaves the running playbacks to the library, which keeps them alive on purpose, because
# freeing them after it has unloaded would crash. Godot then counts them and what they hold.
ALLOWED_QUIT_PLAYING='^WARNING: [0-9]+ ObjectDB instances were leaked at exit \(run with `--verbose` for details\)\.$'

fail() {
	echo "export smoke: FAIL: $*"
	exit 1
}

[ $# -eq 1 ] || fail "usage: bash tests/export_smoke.sh <addon folder>"
[ "$(uname -s)-$(uname -m)" = "Linux-x86_64" ] || fail "needs Linux x86_64, this is $(uname -s) $(uname -m)"
[ -d "$1" ] || fail "no such folder: $1"
addon=$(cd "$1" && pwd)
tests=$(cd "$(dirname "$0")" && pwd)
godot=$(command -v "${GODOT_BIN:-godot}") || fail "Godot editor not found. Set GODOT_BIN to a Godot 4.7 editor binary."
godot=$(realpath "$godot")
templates=${GODOT_TEMPLATES:-${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/4.7.stable}
command -v timeout >/dev/null || fail "'timeout' (GNU coreutils) not found"

missing=()
for file in plugin.cfg godot_synth.gdextension bin/libgodot_synth.linux.release.x86_64.so bin/libgodot_synth.linux.debug.x86_64.so; do
	[ -f "$addon/$file" ] || missing+=("$addon/$file")
done
for file in linux_release.x86_64 linux_debug.x86_64; do
	[ -f "$templates/$file" ] || missing+=("$templates/$file (export template, set GODOT_TEMPLATES)")
done
if [ "${#missing[@]}" -gt 0 ]; then
	printf 'export smoke: missing: %s\n' "${missing[@]}"
	fail "cannot start"
fi
templates=$(cd "$templates" && pwd)

work=$(mktemp -d "${TMPDIR:-/tmp}/godot-synth-export.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT TERM
project=$work/project
logs=$work/logs
mkdir -p "$project/addons" "$project/smoke" "$logs"
# Keep the editor's settings and the game's user:// out of the real home directory.
export HOME=$work/home XDG_DATA_HOME=$work/home/data XDG_CONFIG_HOME=$work/home/config XDG_CACHE_HOME=$work/home/cache
mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"

# Prints the lines of a log that are errors. With "warnings" as second argument, warnings too;
# a third argument is a regular expression for lines to leave out.
bad_lines() {
	local kinds='ERROR'
	[ -z "${2:-}" ] || kinds='ERROR|WARNING'
	# The editor colours some lines even when they go to a file.
	local lines
	lines=$(sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -E "^[[:space:]]*(USER |SCRIPT |USER SCRIPT )?($kinds):|Parse Error|handle_crash|Program crashed" || true)
	[ -z "${3:-}" ] || lines=$(grep -E -v -e "$3" <<<"$lines" || true)
	printf '%s' "$lines"
}

# step <name> <seconds> <command...>: a time-limited step whose output must have no error.
step() {
	local name=$1 limit=$2 log=$logs/$1.log code=0
	shift 2
	timeout -k 10 "$limit" "$@" >"$log" 2>&1 </dev/null || code=$?
	if [ "$code" -ne 0 ] || [ -n "$(bad_lines "$log")" ]; then
		echo "--- output of $name (last 40 lines) ---"
		tail -n 40 "$log"
		[ "$code" -ne 124 ] && [ "$code" -ne 137 ] || fail "$name did not finish within $limit s"
		fail "$name failed (exit $code)"
	fi
}

cp -R "$addon" "$project/addons/godot_synth"
# The main scene needs the patches, which only the addon's classes can save: name it afterwards.
grep -v '^run/main_scene=' "$tests/export_smoke/project.godot" >"$project/project.godot"
cp "$tests"/export_smoke/{make_patches.gd,instruments.json} "$project/smoke/"

step import-addon 180 "$godot" --headless --path "$project" --import
step make-patches 60 "$godot" --headless --audio-driver Dummy --path "$project" -s res://smoke/make_patches.gd
cp "$tests/export_smoke/project.godot" "$project/"
cp "$tests"/export_smoke/{main.tscn,main.gd,assigned.cue,by_path.cue} "$project/smoke/"
step import-game 180 "$godot" --headless --path "$project" --import

# preset <number> <name> <export_filter> <include_filter> <extra line>
preset() {
	cat <<PRESET
[preset.$1]

name="$2"
platform="Linux"
runnable=true
export_filter="$3"
$5
include_filter="$4"
exclude_filter=""
export_path=""

[preset.$1.options]

custom_template/debug="$templates/linux_debug.x86_64"
custom_template/release="$templates/linux_release.x86_64"
binary_format/architecture="x86_64"
binary_format/embed_pck=false

PRESET
}
{
	preset 0 all all_resources "" ""
	# Godot takes only what the scene depends on. The extension, the addon's scripts (reached by
	# class_name) and its instrument catalog are not dependencies, and no export plugin can add the
	# first two, so the include filter names them, as docs/cue-language.md says. assigned.cue comes with the
	# scene; by_path.cue is loaded by path, so the filter names it too. The project catalog and its
	# patch are left to the addon's export plugin.
	preset 1 scene scenes "addons/godot_synth/*.gdextension,addons/godot_synth/*.gd,addons/godot_synth/*.json,smoke/by_path.cue" 'export_files=PackedStringArray("res://smoke/main.tscn")'
} >"$project/export_presets.cfg"

failed=0
# play <name> <folder of the game> <allowed lines> <game argument>
play() {
	local name=$1 log=$logs/run-$1.log code=0 bad
	(cd "$2" && timeout -k 10 90 ./smoke.x86_64 --headless --audio-driver Dummy -- "$4") >"$log" 2>&1 </dev/null || code=$?
	bad=$(bad_lines "$log" warnings "$3")
	grep -E '^(PASS|FAIL|SMOKE)' "$log" || true
	if [ "$code" -ne 0 ] || [ -n "$bad" ] || ! grep -q -E '^SMOKE DONE [0-9]+ checks, 0 failed$' "$log"; then
		failed=1
		[ -z "$bad" ] || printf 'Unexpected errors or warnings:\n%s\n' "$bad"
		if [ "$code" -eq 124 ] || [ "$code" -eq 137 ]; then
			echo "The game did not quit within 90 s."
		elif [ "$code" -gt 128 ]; then
			echo "The game crashed (signal $((code - 128))). A release template crashes where a debug one reports a script error."
		fi
		echo "FAILED: $name (exit $code). Last 40 lines:"
		tail -n 40 "$log"
	fi
}

for mode in all scene; do
	for template in release debug; do
		run=$mode-$template
		out=$work/out/$run
		mkdir -p "$out"
		step "export-$run" 300 "$godot" --headless --path "$project" "--export-$template" "$mode" "$out/smoke.x86_64"
		[ -x "$out/smoke.x86_64" ] && [ -f "$out/smoke.pck" ] || { tail -n 40 "$logs/export-$run.log"; fail "export-$run wrote no game"; }

		echo "=== $mode resources, $template template ==="
		play "$run" "$out" "" "--expect=$template"
		play "$run-quit-playing" "$out" "$ALLOWED_QUIT_PLAYING" "--quit-playing"
	done
done

[ "$failed" -eq 0 ] || fail "see above"
echo "export smoke: all runs passed in ${SECONDS} s"
