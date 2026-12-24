#!/usr/bin/env bash
# Writes project/addons/godot_synth/presets/*.tres from the preset classes.
# Needs a built library. Run after changing a preset class:
#   GODOT_BIN=/path/to/godot bash tools/write_preset_files.sh
# It works in a copy of the project, so that no project setting is changed here.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
godot="${GODOT_BIN:-/c/Godot/4.7/Godot_v4.7-stable_win64_console.exe}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cp -r "$root/project" "$work/project"
plugin="$work/project/addons/preset_writer"
mkdir -p "$plugin"
cp "$root/tools/write_preset_files.gd" "$plugin/"
printf '[plugin]\nname="Preset writer"\ndescription=""\nauthor=""\nversion="1"\nscript="write_preset_files.gd"\n' > "$plugin/plugin.cfg"
# Only this plugin, so that nothing else runs in the copy.
sed -i '/^\[editor_plugins\]/,/^\[/{/^enabled=/d;}' "$work/project/project.godot"
printf '\n[editor_plugins]\n\nenabled=PackedStringArray("res://addons/preset_writer/plugin.cfg")\n' >> "$work/project/project.godot"

# The first import finds the classes of the extension.
"$godot" --headless --path "$work/project" --import > "$work/import.log" 2>&1 || true
"$godot" --headless --editor --path "$work/project" > "$work/write.log" 2>&1 || { cat "$work/write.log"; exit 1; }
grep -q "PRESETS WRITTEN" "$work/write.log" || { cat "$work/write.log"; exit 1; }
cp -r "$work/project/addons/godot_synth/presets/." "$root/project/addons/godot_synth/presets/"
echo "Wrote project/addons/godot_synth/presets"
