#!/usr/bin/env bash
# Finds what makes the audio thread wait: an allocation, a free, a lock, a sleep
# or a file access anywhere in the mix, with the stack that made it.
#
#   bash tools/rt_check.sh [-j <n>] [tests/test_x.gd ...]
#
# The mix here is the playback's, the speakers' and drivers', and the voice and
# master chain of SynthOfflineRenderer. Only code that a test runs is checked.
# Not seen: what does not go through the watched functions (for one
# std::timed_mutex::try_lock_for, stat, printf; a condition_variable::wait_for
# only through its mutex), and the engine's lock on a Ref copy of an object with
# several owners, which it takes only at low reference counts.
#
# Needs Linux x86_64, gcc, addr2line, python3 and GODOT_BIN (the Godot 4.7 editor).
#
# It builds the extension with rt_check=yes into build/rt_check/ (the library in
# project/addons is not touched), builds the watcher tests/rt_check/rt_watch.c,
# and runs the headless tests with the watcher preloaded: offline renders run the
# mix on the calling thread, and the Dummy audio driver runs a real audio thread.
# Without script names it runs every script that tests/verify.sh runs. That took 12
# to 16 minutes with -j 2 on a busy 4 core machine, less with more cores, after
# the first build (which compiles godot-cpp unless the copy in the repository has
# been built with the same options).
#
# Exit 0: nothing found beyond tests/rt_check/suppressions.txt. Exit 1: a
# violation (FAIL lines), a script that failed, a suppression that matches nothing
# (full run only), or a check that did not prove itself: before the scripts,
# tests/rt_check/rt_selftest.gd runs with a deliberate allocation in the mix, which
# must be found.
#
# SCONS_ARGS adds build options (e.g. debug_symbols=no to reuse a godot-cpp built
# with it), SCONS_JOBS sets the build's -j, PYTHON_BIN the Python.
set -u
cd "$(dirname "$0")/.."
root=$PWD
case "$root" in
	*[[:space:]:]*)
		echo "rt_check: the repository's path must have no space or colon (LD_PRELOAD splits it): $root"
		exit 2
		;;
esac

if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
	echo "rt_check: only on Linux x86_64"
	exit 2
fi
GODOT="${GODOT_BIN:?set GODOT_BIN to the Godot 4.7 editor binary}"
PY="${PYTHON_BIN:-python3}"

jobs=$(nproc)
scripts=()
full=0
while [ $# -gt 0 ]; do
	case "$1" in
		-j) jobs="${2:?-j needs a number}"; shift ;;
		-j*) jobs="${1#-j}" ;;
		-*) echo "usage: bash tools/rt_check.sh [-j <n>] [tests/test_x.gd ...]" >&2; exit 2 ;;
		*) scripts+=("$1") ;;
	esac
	shift
done
if [ "${#scripts[@]}" -eq 0 ]; then
	full=1
	scripts=(tests/offline_render.gd tests/smoke.gd)
	for f in tests/test_*.gd; do
		case "$f" in tests/test_*perf*.gd) continue ;; esac
		scripts+=("$f")
	done
fi

work="$root/build/rt_check"
tree="$work/tree"
out="$work/out"
rm -rf "$out" "$tree/project"
[ -d "$tree" ] && find "$tree" -maxdepth 1 -type l -delete
mkdir -p "$tree" "$out"

# A copy of the sources, so that object files and libraries of the two kinds of
# build never meet. Its objects and godot-cpp stay between runs.
if [ ! -d "$tree/godot-cpp" ]; then
	cp -a godot-cpp "$tree/godot-cpp"
	[ -e .sconsign.dblite ] && cp -a .sconsign.dblite "$tree/"
fi
[ -d "$tree/src" ] && find "$tree/src" -type f \( -name '*.cpp' -o -name '*.h' \) -delete
tar --exclude='*.os' --exclude='*.o' --exclude='src/gen' -cf - src doc_classes SConstruct methods.py | tar -xf - -C "$tree"
# What the tests read besides.
for entry in *; do
	case "$entry" in
		src | project | godot-cpp | godot_synth | build | doc_classes | SConstruct | methods.py) ;;
		*) ln -sfn "$root/$entry" "$tree/$entry" ;;
	esac
done
tar --exclude='project/.godot' --exclude='project/addons/godot_synth/bin' -cf - project | tar -xf - -C "$tree"

echo "building with rt_check=yes into build/rt_check/ ..."
# shellcheck disable=SC2086
if ! (cd "$tree" && "$PY" -m SCons target=template_debug platform=linux arch=x86_64 rt_check=yes -j"${SCONS_JOBS:-$jobs}" ${SCONS_ARGS:-}) >"$out/build.log" 2>&1; then
	echo "FAIL build (last 40 lines of $out/build.log):"
	tail -40 "$out/build.log"
	exit 1
fi
if ! gcc -std=gnu11 -O1 -g -fPIC -shared -fno-builtin -fvisibility=hidden -Wall -Wextra -Wno-unused-parameter \
	tests/rt_check/rt_watch.c -o "$work/rt_watch.so" -ldl -lpthread; then
	echo "FAIL build of the watcher"
	exit 1
fi
timeout 300 "$GODOT" --headless --path "$tree/project" --import >/dev/null 2>&1 || true

run_one() {
	local name log code
	name=$(basename "$1" .gd)
	log="$RT_OUT/$name.log"
	# A user:// of its own, so that scripts run side by side do not meet there.
	timeout 600 env XDG_DATA_HOME="$RT_OUT/data/$name" LD_PRELOAD="$RT_WATCH" SYNTH_RT_REPORT="$RT_OUT/$name.report" \
		"$RT_GODOT" --headless --audio-driver Dummy --path "$RT_PROJECT" -s "../$1" >"$log" 2>&1
	code=$?
	if [ "$code" -ne 0 ] || grep -q -E '^(FAIL|SCRIPT ERROR|Parse Error)' "$log"; then
		echo "$1 (exit $code, $log)" >"$RT_OUT/$name.failed"
		echo "failed: $1 (exit $code)"
	else
		echo "ran: $1"
	fi
}
export -f run_one
export RT_OUT="$out" RT_WATCH="$work/rt_watch.so" RT_GODOT="$GODOT" RT_PROJECT="$tree/project"

SYNTH_RT_SELFTEST=1 run_one tests/rt_check/rt_selftest.gd >/dev/null
selftest_args=("$out/rt_selftest.report")
[ -e "$out/rt_selftest.failed" ] && { echo "FAIL the self-test script did not run:"; tail -20 "$out/rt_selftest.log"; exit 1; }
"$PY" tests/rt_check/rt_report.py --selftest "${selftest_args[@]}" || exit 1

printf '%s\n' "${scripts[@]}" | xargs -P "$jobs" -I{} bash -c 'run_one "$1"' _ {}

code=0
report_args=(--suppressions tests/rt_check/suppressions.txt)
[ "$full" -eq 1 ] && report_args+=(--all-used)
for s in "${scripts[@]}"; do
	report_args+=("$out/$(basename "$s" .gd).report")
done
"$PY" tests/rt_check/rt_report.py "${report_args[@]}" || code=1
for f in "$out"/*.failed; do
	[ -e "$f" ] || continue
	echo "FAIL script failed: $(cat "$f")"
	code=1
done
exit $code
