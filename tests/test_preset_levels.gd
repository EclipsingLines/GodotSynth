extends SceneTree
# Levels of every built-in preset class and every cue catalog instrument: no NaN,
# no clipping, not silent, and each catalog trim_db lands on its target.
# Prints one LEVEL line per render (peak dBFS, integrated loudness LUFS).
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_preset_levels.gd

const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")
const CatalogScript = preload("res://addons/godot_synth/cue/cue_catalog.gd")

const SR := 44100
# A preset is silent when its peak stays under this.
const SILENT_DBFS := -60.0

# Catalog targets. Sustained sounds are matched by integrated loudness of a held
# note. Percussive ones (no sustain) have no steady level, and their loudness
# depends on how often they are hit, so they are matched by sample peak.
const SUSTAINED: Array[String] = ["bass", "lead", "pad"]
const PERCUSSIVE: Array[String] = ["arp", "hat", "kick", "snare"]
const SUSTAINED_LUFS := -19.0
const PERCUSSIVE_PEAK_DBFS := -10.0
const TOLERANCE_DB := 0.5
const PEAK_DRAWS := 9

# Known failures, "<name>/<check>". Each prints XFAIL while it fails and FAIL once
# it passes, so that the entry gets removed.
const KNOWN_FAILURES := {
	"HiHatPreset/not silent": "the bitcrush holds one sample longer than the hat decays",
	"hat/not silent": "the bitcrush holds one sample longer than the hat decays",
	"BassPreset/no clipping": "over full scale at C4; under it at the catalog note C2",
}

var failures: Array[String] = []
var known_seen: Array[String] = []

func check(name: String, ok: bool, detail: String) -> void:
	var known := KNOWN_FAILURES.has(name)
	if known:
		known_seen.append(name)
	if known and not ok:
		print("XFAIL " + name + ": " + detail + " (" + KNOWN_FAILURES[name] + ")")
		return
	if known:
		ok = false
		detail = "unexpectedly passed, remove it from KNOWN_FAILURES: " + detail
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func all_finite(samples: PackedFloat32Array) -> bool:
	for v in samples:
		if not is_finite(v):
			return false
	return true

# `count` copies of one hit, `spacing` samples apart, tails overlapping.
func repeat(one: PackedVector2Array, spacing: int, count: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(spacing * count)
	for k in count:
		for i in mini(one.size(), out.size() - k * spacing):
			out[k * spacing + i] += one[i]
	return out

# Renders cfg, runs the NaN, clipping and silence checks and returns the metrics.
# hits = false: one note held 3 s of 5. hits = true: eighth-second notes every half second.
func measure(label: String, cfg: SynthConfiguration, note: int, hits: bool) -> Dictionary:
	var seconds := 2.0 if hits else 5.0
	var release := 0.125 if hits else 3.0
	var bad_before := SynthOfflineRenderer.get_non_finite_sample_count()
	var out := SynthOfflineRenderer.render_note_stereo(cfg, note, 1.0, seconds, release)
	var bad := SynthOfflineRenderer.get_non_finite_sample_count() - bad_before
	# The stereo render silences NaN, so look at the raw voice too.
	var raw := SynthOfflineRenderer.render_note(cfg, note, 1.0, seconds, release)
	check(label + "/finite", bad == 0 and not out.is_empty() and all_finite(raw), "%d non-finite" % bad)
	if hits:
		out = repeat(out, SR / 2, 8)
	var total: Dictionary = Analysis.analyze(out, SR, []).total
	print("LEVEL %-22s peak %7.2f dBFS  %7.2f LUFS" % [label, total.peak_dbfs, total.lufs])
	check(label + "/no clipping", total.clipped_samples == 0, "%d clipped samples, peak %.2f dBFS" % [total.clipped_samples, total.peak_dbfs])
	check(label + "/not silent", total.peak_dbfs > SILENT_DBFS, "peak %.2f dBFS" % total.peak_dbfs)
	return total

# Median sample peak of the percussive hit pattern over PEAK_DRAWS renders. Noise is
# drawn from one process-wide sequence, so the peak of a single render of a noise
# drum moves by over 2 dB with whatever happened to be rendered before it.
func median_peak_dbfs(cfg: SynthConfiguration, note: int) -> float:
	var peaks: Array[float] = []
	for k in PEAK_DRAWS:
		var out := repeat(SynthOfflineRenderer.render_note_stereo(cfg, note, 1.0, 2.0, 0.125), SR / 2, 8)
		var total: Dictionary = Analysis.analyze(out, SR, []).total
		peaks.append(total.peak_dbfs)
	peaks.sort()
	return peaks[PEAK_DRAWS / 2]

func _initialize() -> void:
	var classes := Array(ClassDB.get_inheriters_from_class("VASynthPreset"))
	classes.sort()
	check("preset classes found", classes.size() >= 20, str(classes.size()))
	for cls: String in classes:
		var cfg := VASynthConfiguration.new()
		cfg.set_preset(ClassDB.instantiate(cls))
		measure(cls, cfg, 60, false)

	var catalog = CatalogScript.load_default()
	check("catalog loads", catalog.errors.is_empty(), str(catalog.errors))
	for inst: String in catalog.instrument_names():
		var percussive := PERCUSSIVE.has(inst)
		check(inst + "/has a level class", percussive or SUSTAINED.has(inst), "add it to SUSTAINED or PERCUSSIVE")
		var note: int = catalog.default_note(inst)
		var total := measure(inst, catalog.create_configuration(inst), note, percussive)
		if inst == "hat":
			# No trim until it makes a sound.
			check("hat has no trim", catalog.trim_db(inst) == 0.0, str(catalog.trim_db(inst)))
			continue
		if percussive:
			var peak := median_peak_dbfs(catalog.create_configuration(inst), note)
			check(inst + "/on peak target", absf(peak - PERCUSSIVE_PEAK_DBFS) <= TOLERANCE_DB,
					"median %.2f dBFS, target %.1f, trim %.1f" % [peak, PERCUSSIVE_PEAK_DBFS, catalog.trim_db(inst)])
		else:
			check(inst + "/on loudness target", absf(total.lufs - SUSTAINED_LUFS) <= TOLERANCE_DB,
					"%.2f LUFS, target %.1f, trim %.1f" % [total.lufs, SUSTAINED_LUFS, catalog.trim_db(inst)])

	var bad := CatalogScript.from_dict({"version": 1, "instruments": {"x": {"preset": "BassPreset", "trim_db": 3.0}}})
	check("a positive trim_db is an error", not bad.errors.is_empty() and bad.trim_db("x") == 0.0, str(bad.errors))
	for name: String in KNOWN_FAILURES:
		check("known failure still checked: " + name, known_seen.has(name), "")

	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
