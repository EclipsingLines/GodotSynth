extends SceneTree
# Preset repair: every preset's pitch is a semitone offset and its filter cutoff is in Hz (musical
# presets first), then every VA preset's ranges, movement, level, length and saving.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_preset_repair.gd

const Analysis = preload("res://addons/godot_synth/cue/cue_audio_analysis.gd")

const SR := 44100.0
const C4_HZ := 261.626

var failures: Array[String] = []

# cls: preset class. band: the Hz range every cutoff the preset can reach must lie in
# (the intent: bass 300-800, pad 1-2 kHz, kick low, snare/hat 1-6 kHz, lead/arp 1-2 kHz).
# bipolar: the cutoff source is an LFO (cutoff = base +/- mod_amount).
# dur: render length in seconds. pitch: steady window [from, to] in seconds for the f0 check,
# empty for the noise based drums (no pitch check).
var specs: Array[Dictionary] = [
	{"cls": "BassPreset", "band": [250.0, 900.0], "bipolar": false, "dur": 1.0, "pitch": [0.4, 0.55]},
	{"cls": "LeadSynthPreset", "band": [900.0, 2200.0], "bipolar": false, "dur": 1.0, "pitch": [0.45, 0.6]},
	{"cls": "PadSynthPreset", "band": [900.0, 2200.0], "bipolar": true, "dur": 3.0, "pitch": [2.6, 2.75]},
	{"cls": "KickDrumPreset", "band": [50.0, 600.0], "bipolar": false, "dur": 0.5, "pitch": []},
	{"cls": "SnareDrumPreset", "band": [900.0, 6500.0], "bipolar": false, "dur": 0.5, "pitch": []},
	{"cls": "HiHatPreset", "band": [900.0, 6500.0], "bipolar": false, "dur": 0.5, "pitch": []},
	{"cls": "ArpeggiatorPreset", "band": [900.0, 2200.0], "bipolar": false, "dur": 0.5, "pitch": [0.015, 0.115]},
]

func check(name: String, ok: bool, detail: String) -> void:
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

func make_cfg(cls: String) -> VASynthConfiguration:
	var cfg := VASynthConfiguration.new()
	cfg.set_preset(ClassDB.instantiate(cls))
	return cfg

# Cutoff parameter of effect 0 (the filter in all seven presets); null if there is none.
func cutoff_of(cfg: VASynthConfiguration) -> ModulatedParameter:
	var chain: EffectChain = cfg.effect_chain
	if chain == null or chain.get_effects().is_empty():
		return null
	var fx: SynthAudioEffect = chain.get_effects()[0]
	return fx.get_parameter("cutoff")

func rms(s: PackedFloat32Array, from: int, to: int) -> float:
	var sum := 0.0
	for i in range(from, to):
		sum += s[i] * s[i]
	return sqrt(sum / float(maxi(to - from, 1)))

func all_finite(s: PackedFloat32Array) -> bool:
	for v in s:
		if is_nan(v) or is_inf(v):
			return false
	return true

# Fundamental by autocorrelation over s[from, to): the first local maximum within 90% of the
# best one in the lag range 120..1200 Hz. 0.0 when there is no clear period.
func estimate_f0(s: PackedFloat32Array, from: int, to: int) -> float:
	var min_lag := int(SR / 1200.0)
	var max_lag := int(SR / 120.0)
	var m := (to - from) - max_lag - 1
	if m < 1000:
		return 0.0
	var r := PackedFloat32Array()
	r.resize(max_lag + 2)
	var best := 0.0
	for lag in range(min_lag, max_lag + 1):
		var acc := 0.0
		for i in range(from, from + m):
			acc += s[i] * s[i + lag]
		r[lag] = acc
		best = maxf(best, acc)
	if best <= 0.0:
		return 0.0
	for lag in range(min_lag + 1, max_lag):
		if r[lag] >= 0.9 * best and r[lag] >= r[lag - 1] and r[lag] >= r[lag + 1]:
			return SR / float(lag)
	return 0.0

# Energy of the first `n` samples from `lo` Hz up to Nyquist, as a share of all of it (DFT).
func share_above(s: PackedFloat32Array, n: int, lo: float, sr: int) -> float:
	var total := 0.0
	var high := 0.0
	for k in range(1, n / 2):
		var c := 2.0 * cos(TAU * k / n)
		var s1 := 0.0
		var s2 := 0.0
		for i in n:
			var s0 := s[i] + c * s1 - s2
			s2 = s1
			s1 = s0
		var power := s1 * s1 + s2 * s2 - c * s1 * s2
		total += power
		if float(k) * sr / n >= lo:
			high += power
	return high / maxf(total, 1.0e-20)

# A single hit of a closed hi-hat: about as loud as the other drums, mostly high, and short.
func check_closed_hat(cfg: VASynthConfiguration) -> void:
	for sr: int in [44100, 48000]:
		var hit := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 0.5, -1.0, sr)
		var peak := 0.0
		for v in hit:
			peak = maxf(peak, absf(v))
		var last := 0
		for i in hit.size():
			if absf(hit[i]) > peak * 0.01:
				last = i
		var db := linear_to_db(maxf(peak, 1.0e-9))
		check("hi-hat level @%d" % sr, db > -10.0 and db < -2.0, "peak %.2f dBFS" % db)
		var high := share_above(hit, 2048, 3000.0, sr)
		check("hi-hat spectrum @%d" % sr, high > 0.8, "%.0f%% of the energy above 3 kHz" % (100.0 * high))
		var ms := 1000.0 * last / sr
		check("hi-hat length @%d" % sr, ms > 40.0 and ms < 150.0, "-40 dB after %.0f ms" % ms)

# --- All VA presets ---------------------------------------------------------

# Seconds after note-off by which each preset has fallen under -60 dBFS.
const ENDS_WITHIN := {
	"VADefaultPreset": 1.0, "UIAcceptPreset": 0.5, "UIDeclinePreset": 1.0, "UIHoverPreset": 0.3,
	"UIConfirmPreset": 1.0, "UIErrorPreset": 0.5, "UINotificationPreset": 1.5, "WindPreset": 6.0,
	"FootstepPreset": 0.5, "WaterDropPreset": 0.8, "LaserBeamPreset": 0.5, "ExplosionPreset": 4.0,
	"GunShotPreset": 1.5, "BassPreset": 1.0, "LeadSynthPreset": 2.0, "PadSynthPreset": 6.0,
	"KickDrumPreset": 0.5, "SnareDrumPreset": 1.0, "HiHatPreset": 0.5, "ArpeggiatorPreset": 4.0,
}
# UI sounds and one-shots: their peak at note 60 lies in -10..-6 dBFS. The two below are clipped
# hard enough to be loud for their peak, so theirs lies about 3 dB lower.
const ONE_SHOTS: Array[String] = ["UIAcceptPreset", "UIDeclinePreset", "UIHoverPreset", "UIConfirmPreset",
	"UIErrorPreset", "UINotificationPreset", "FootstepPreset", "WaterDropPreset", "LaserBeamPreset",
	"ExplosionPreset", "GunShotPreset"]
const PEAK_RANGE := {"UIErrorPreset": [-13.0, -9.0], "LaserBeamPreset": [-13.0, -9.0]}
# A tap (note-off at 50 ms) on each one-shot: "ends" is the latest time in seconds it may still be
# above -60 dBFS, and each entry of "levels" is [from, to, lowest, highest]: the RMS of that stretch
# in dB against the first 40 ms. A lowest says something is still heard there (a tail, a second
# note), a highest that the sound has fallen by then.
const TAPS := {
	"UIAcceptPreset": {"ends": 0.3, "levels": [[0.10, 0.14, -15.0, 6.0]]},
	"UIDeclinePreset": {"ends": 0.8, "levels": [[0.20, 0.28, -5.0, 9.0]]},
	"UIHoverPreset": {"ends": 0.15, "levels": [[0.04, 0.06, -14.0, 0.0]]},
	"UIConfirmPreset": {"ends": 0.6, "levels": [[0.12, 0.20, -10.0, 3.0]]},
	"UIErrorPreset": {"ends": 0.45, "levels": [[0.12, 0.20, -6.0, 1.0], [0.20, 0.26, -15.0, 0.0]]},
	"UINotificationPreset": {"ends": 1.1, "levels": [[0.12, 0.20, -14.0, 0.0]]},
	"FootstepPreset": {"ends": 0.3, "levels": [[0.04, 0.08, -12.0, 0.0], [0.12, 0.16, -80.0, -20.0]]},
	"WaterDropPreset": {"ends": 0.6, "levels": [[0.08, 0.12, -13.0, -2.0]]},
	"LaserBeamPreset": {"ends": 0.3, "levels": [[0.04, 0.08, -6.0, 3.0], [0.08, 0.12, -9.0, 1.0]]},
	# Body, then a tail that falls evenly.
	"ExplosionPreset": {"ends": 1.6, "levels": [[0.2, 0.4, -5.0, 1.0], [0.6, 0.8, -15.0, -3.0], [0.8, 1.0, -23.0, -9.0]]},
	# A crack that falls at once, then a tail.
	"GunShotPreset": {"ends": 0.52, "levels": [[0.16, 0.20, -15.0, -5.0], [0.20, 0.24, -23.0, -9.0]]},
}
# [time, Hz] pairs of the pitch movement at note 60, measured with sine waves and no effects.
# Each window is 30 ms from the time given.
const MOVEMENT := {
	"UIAcceptPreset": [[0.11, 523.3], [0.14, 523.3]],
	"UIDeclinePreset": [[0.26, 130.8], [0.45, 130.8]],
	"UIHoverPreset": [[0.052, 587.3]],
	"UIConfirmPreset": [[0.02, 261.6], [0.12, 392.0]],
	"UIErrorPreset": [[0.04, 349.2], [0.15, 246.9]],
	"UINotificationPreset": [[0.02, 523.3], [0.15, 659.3]],
	"WaterDropPreset": [[0.09, 1046.5], [0.16, 1046.5]],
	"LaserBeamPreset": [[0.16, 261.6], [0.4, 261.6]],
}
# [ratio, seconds]: the pitch at that time against the pitch at the start. Above 1 it has to have
# risen by more than the ratio, below 1 fallen below it.
const DIRECTION := {
	"UIHoverPreset": [1.05, 0.055], "WaterDropPreset": [1.5, 0.09], "UIAcceptPreset": [1.5, 0.1],
	"UIDeclinePreset": [0.8, 0.3], "LaserBeamPreset": [0.5, 0.16], "FootstepPreset": [0.9, 0.06],
	"GunShotPreset": [0.85, 0.05], "ExplosionPreset": [0.85, 0.4],
}

# The preset's pitch movement alone: three sines and no effects.
func bare_sine(cls: String) -> VASynthConfiguration:
	var cfg := make_cfg(cls)
	cfg.effect_chain = null
	cfg.bottom_waveform = 0
	cfg.middle_waveform = 0
	cfg.top_waveform = 0
	return cfg

# Frequency from the upward zero crossings in the 30 ms (or `seconds`) from `t`.
func crossing_hz(s: PackedFloat32Array, t: float, seconds := 0.03) -> float:
	var first := -1.0
	var last := 0.0
	var periods := 0
	for i in range(int(t * SR) + 1, mini(int((t + seconds) * SR), s.size())):
		if s[i - 1] < 0.0 and s[i] >= 0.0:
			var x := i - 1 + s[i - 1] / (s[i - 1] - s[i])
			if first < 0.0:
				first = x
			else:
				periods += 1
			last = x
	return 0.0 if periods == 0 else SR * periods / (last - first)

# Spectral centroid in Hz of the 2048 samples from `t` (Hann window, DFT).
func centroid(s: PackedFloat32Array, t: float) -> float:
	const N := 2048
	var from := int(t * SR)
	var x := PackedFloat32Array()
	x.resize(N)
	for i in N:
		x[i] = s[from + i] * (0.5 - 0.5 * cos(TAU * i / N))
	var total := 0.0
	var weighted := 0.0
	for k in range(1, N / 2):
		var c := 2.0 * cos(TAU * k / N)
		var s1 := 0.0
		var s2 := 0.0
		for i in N:
			var s0 := x[i] + c * s1 - s2
			s2 = s1
			s1 = s0
		var power := s1 * s1 + s2 * s2 - c * s1 * s2
		total += power
		weighted += power * k * SR / N
	return weighted / maxf(total, 1.0e-20)

func median(values: Array[float]) -> float:
	values.sort()
	return values[values.size() / 2]

# Median of the centroid at `t` over five renders of note `note`: the noise is random.
func median_centroid(cfg: VASynthConfiguration, note: float, t: float, release_at := -1.0) -> float:
	var values: Array[float] = []
	for k in 5:
		values.append(centroid(SynthOfflineRenderer.render_note(cfg, note, 1.0, t + 0.1, release_at), t))
	return median(values)

func mean_centroid(cfg: VASynthConfiguration, note: float) -> float:
	var sum := 0.0
	for k in 2:
		var out := SynthOfflineRenderer.render_note(cfg, note, 1.0, 2.7)
		for i in 12:
			sum += centroid(out, 1.5 + 0.1 * i) / 24.0
	return sum

func peak_of(s: PackedFloat32Array) -> float:
	var peak := 0.0
	for v in s:
		peak = maxf(peak, absf(v))
	return peak

# Pitch and every filter cutoff: whatever the source does, the value is not held at a limit.
func check_ranges(cls: String, cfg: VASynthConfiguration) -> void:
	var params := {"pitch": cfg.pitch_modulation}
	if cfg.effect_chain != null:
		var effects := cfg.effect_chain.get_effects()
		for i in effects.size():
			var cutoff: ModulatedParameter = effects[i].get_parameter("cutoff")
			if cutoff != null:
				params["fx%d.cutoff" % i] = cutoff
				check(cls + " cutoff is in Hz", cutoff.mod_min == 20.0 and cutoff.mod_max == 20000.0 and cutoff.base_value >= 100.0,
						"base %.1f, range %.1f..%.1f" % [cutoff.base_value, cutoff.mod_min, cutoff.mod_max])
	for label: String in params:
		var p: ModulatedParameter = params[label]
		var source: ModulationSource = p.source
		var reached: Array[float] = [p.base_value]
		if source != null:
			var bipolar := source is LFO or source is KeyboardTrackingModSource
			match p.mod_type:
				0: # additive
					reached.append(p.base_value + p.mod_amount)
					if bipolar:
						reached.append(p.base_value - p.mod_amount)
				2: # absolute
					reached = [0.0, p.mod_amount]
				3: # gate
					reached.append(p.base_value + p.mod_amount)
		var inside := true
		for v in reached:
			inside = inside and v >= p.mod_min - 0.001 and v <= p.mod_max + 0.001
		check("%s %s not pinned" % [cls, label], inside, "reaches %s, range %.0f..%.0f" % [str(reached), p.mod_min, p.mod_max])

func check_usable(cls: String, cfg: VASynthConfiguration) -> void:
	var wind := cls == "WindPreset"
	var worst := 0.0
	var worst_at := ""
	var finite := true
	for sr: int in [44100, 48000]:
		for note in range(36, 85, 6):
			var out := SynthOfflineRenderer.render_note(cfg, note, 1.0, 4.0 if wind else 1.0, -1.0, sr)
			finite = finite and all_finite(out)
			if peak_of(out) > worst:
				worst = peak_of(out)
				worst_at = "note %d at %d" % [note, sr]
	check(cls + " finite over notes 36..84", finite, "")
	check(cls + " under full scale over notes 36..84", worst <= 1.0, "%.2f dBFS, %s" % [linear_to_db(worst), worst_at])

func check_length(cls: String, cfg: VASynthConfiguration) -> void:
	var off := 3.0 if cls == "WindPreset" else 0.5
	var limit: float = ENDS_WITHIN.get(cls, 0.0)
	var out := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, off + limit + 2.0, off)
	var last := 0
	for i in out.size():
		if absf(out[i]) > 0.001:
			last = i
	check(cls + " ends after note-off", limit > 0.0 and last > 0 and last / SR <= off + limit,
			"under -60 dBFS %.2f s after note-off, limit %.1f" % [last / SR - off, limit])

func check_pitch_movement(cls: String) -> void:
	var cfg := bare_sine(cls)
	var tone := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 0.6)
	for point: Array in MOVEMENT.get(cls, []):
		var hz := crossing_hz(tone, point[0])
		check("%s pitch at %d ms" % [cls, int(point[0] * 1000.0)], absf(hz - point[1]) < point[1] * 0.03, "%.1f Hz, want %.1f" % [hz, point[1]])
	if DIRECTION.has(cls):
		# Low notes need a longer window to hold two periods.
		var low := cls in ["FootstepPreset", "ExplosionPreset", "GunShotPreset"]
		var window := 0.015
		if low:
			window = 0.09 if cls == "ExplosionPreset" else 0.045
		var start := crossing_hz(tone, 0.002, window)
		var later := crossing_hz(tone, DIRECTION[cls][1], window)
		var want: float = DIRECTION[cls][0]
		var ok := start > 0.0 and later > 0.0 and (later / start > want if want > 1.0 else later / start < want)
		check(cls + (" pitch rises" if want > 1.0 else " pitch falls"), ok, "%.1f Hz to %.1f Hz" % [start, later])
		# Two octaves of notes are two octaves of pitch.
		var lower := crossing_hz(SynthOfflineRenderer.render_note(cfg, 48.0, 1.0, 0.6), 0.002, 0.09 if low else window)
		var higher := crossing_hz(SynthOfflineRenderer.render_note(cfg, 72.0, 1.0, 0.6), 0.002, 0.09 if low else window)
		var ratio := higher / maxf(lower, 0.001)
		check(cls + " follows the note", ratio > 3.6 and ratio < 4.4, "note 72 is %.2f times note 48" % ratio)

func check_character() -> void:
	var laser := make_cfg("LaserBeamPreset")
	var early := median_centroid(laser, 60.0, 0.0)
	var late := median_centroid(laser, 60.0, 0.35)
	check("LaserBeamPreset darkens as it falls", early > 1800.0 and late < 0.6 * early, "%.0f Hz to %.0f Hz" % [early, late])

	var explosion := make_cfg("ExplosionPreset")
	early = median_centroid(explosion, 60.0, 0.0)
	late = median_centroid(explosion, 60.0, 0.8)
	check("ExplosionPreset is a rumble that darkens", early > 150.0 and early < 1500.0 and late < 0.7 * early, "%.0f Hz to %.0f Hz" % [early, late])

	var shot := make_cfg("GunShotPreset")
	early = median_centroid(shot, 60.0, 0.0)
	late = median_centroid(shot, 60.0, 0.3)
	check("GunShotPreset is a noise burst with a darker tail", early > 2500.0 and late < 0.6 * early, "%.0f Hz to %.0f Hz" % [early, late])

	var step := make_cfg("FootstepPreset")
	early = median_centroid(step, 60.0, 0.0)
	check("FootstepPreset is a dull thud", early > 50.0 and early < 800.0, "%.0f Hz" % early)

	# Wind: noise well above the subsonic range, brighter for higher notes, moving in gusts.
	var wind := make_cfg("WindPreset")
	# One window of noise says little: average 24 of them, from 1.5 s to 2.6 s, over two renders.
	var low := mean_centroid(wind, 36.0)
	var high := mean_centroid(wind, 84.0)
	check("WindPreset follows the note in brightness", low > 100.0 and high > 1.15 * low, "%.0f Hz at 36, %.0f Hz at 84" % [low, high])
	# The gust LFO is at its top 1.7 s into the note and at its bottom at 5 s.
	var tops: Array[float] = []
	var bottoms: Array[float] = []
	for k in 3:
		var out := SynthOfflineRenderer.render_note(wind, 60.0, 1.0, 6.0)
		for i in 5:
			tops.append(centroid(out, 1.5 + 0.08 * i))
			bottoms.append(centroid(out, 4.8 + 0.08 * i))
	var top := median(tops)
	var bottom := median(bottoms)
	check("WindPreset gusts", bottom > 80.0 and top > 1.25 * bottom and top < 2000.0, "%.0f Hz in a gust, %.0f Hz between" % [top, bottom])
	var loud: Array[float] = []
	for k in 3:
		var out := SynthOfflineRenderer.render_note_stereo(wind, 60.0, 1.0, 10.0, 8.0)
		loud.append(Analysis.analyze(out, int(SR), []).total.lufs)
	var lufs := median(loud)
	check("WindPreset is comfortably audible", lufs > -27.0 and lufs < -20.0, "%.1f LUFS" % lufs)

func check_one_shot_level(cls: String, cfg: VASynthConfiguration) -> void:
	var peaks: Array[float] = []
	for k in 9:
		peaks.append(linear_to_db(maxf(peak_of(SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 1.0)), 1.0e-9)))
	var db := median(peaks)
	var allowed: Array = PEAK_RANGE.get(cls, [-10.0, -6.0])
	check(cls + " level", db >= allowed[0] and db <= allowed[1], "median peak %.2f dBFS, want %.0f..%.0f" % [db, allowed[0], allowed[1]])

func level_db(s: PackedFloat32Array, from: float, to: float) -> float:
	return linear_to_db(maxf(rms(s, int(from * SR), int(to * SR)), 1.0e-9))

# What a short tap gives, and how the level runs over time. Medians of five renders: noise.
func check_tap(cls: String, cfg: VASynthConfiguration) -> void:
	var spec: Dictionary = TAPS[cls]
	var renders: Array[PackedFloat32Array] = []
	for k in 5:
		renders.append(SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 3.0, 0.05))
	# A tap is as loud at once as a held note ever gets: no slow attack.
	var full := peak_of(SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 1.0))
	var onsets: Array[float] = []
	var ends: Array[float] = []
	for out in renders:
		onsets.append(linear_to_db(maxf(peak_of(out.slice(0, int(0.04 * SR))), 1.0e-9) / maxf(full, 1.0e-9)))
		var last := 0
		for i in out.size():
			if absf(out[i]) > 0.001:
				last = i
		ends.append(last / SR)
	var onset := median(onsets)
	check(cls + " tap starts at once", onset > -4.0, "first 40 ms peak %.1f dB against a held note's" % onset)
	var end := median(ends)
	check(cls + " tap length", end <= spec.ends, "under -60 dBFS after %.2f s, limit %.2f" % [end, spec.ends])
	for window: Array in spec.levels:
		var values: Array[float] = []
		for out in renders:
			values.append(level_db(out, window[0], window[1]) - level_db(out, 0.0, 0.04))
		var db := median(values)
		check("%s tap at %d ms" % [cls, int(window[0] * 1000.0)], db >= window[2] and db <= window[3],
				"%.1f dB from the start, want %.0f..%.0f" % [db, window[2], window[3]])

# A held explosion falls all the way, without a cliff at the end of the body.
func check_explosion_decay(cfg: VASynthConfiguration) -> void:
	var fall: Array[float] = []
	var cliff: Array[float] = []
	for k in 5:
		var out := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 2.0, 1.0)
		fall.append(level_db(out, 1.0, 1.2) - level_db(out, 0.0, 0.2))
		var worst := 0.0
		for i in 8:
			worst = maxf(worst, level_db(out, 0.2 * i, 0.2 * i + 0.2) - level_db(out, 0.2 * i + 0.2, 0.2 * i + 0.4))
		cliff.append(worst)
	var down := median(fall)
	var step := median(cliff)
	check("ExplosionPreset decays while held", down < -6.0, "%.1f dB after 1 s" % down)
	check("ExplosionPreset tail is even", step < 12.0, "largest fall in 200 ms %.1f dB" % step)
	# It is heard as deep: most of the tail lies below 150 Hz.
	var out := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 2.0, 1.0)
	var deep := 1.0 - share_above(out.slice(int(0.8 * SR)), 8192, 150.0, int(SR))
	check("ExplosionPreset tail is deep", deep > 0.6, "%.0f%% of the energy below 150 Hz" % (100.0 * deep))

# The wind's level does not come round again with one LFO's period.
func check_wind_repeat(cfg: VASynthConfiguration) -> void:
	const RATE := 22050
	const STEP := RATE / 10
	const LAG := 67 # 6.7 s, the period of the 0.15 Hz gust
	var out := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, 46.0, -1.0, RATE)
	var levels: Array[float] = []
	var mean := 0.0
	for k in 400:
		var from := 6 * RATE + k * STEP
		levels.append(linear_to_db(maxf(rms(out, from, from + STEP), 1.0e-9)))
		mean += levels[k] / 400.0
	var both := 0.0
	var first := 0.0
	var second := 0.0
	for k in 400 - LAG:
		var x := levels[k] - mean
		var y := levels[k + LAG] - mean
		both += x * y
		first += x * x
		second += y * y
	var r := both / maxf(sqrt(first * second), 1.0e-9)
	check("WindPreset gusts do not repeat", r < 0.5, "level correlates %.2f with itself 6.7 s later" % r)

# Everything that decides how a configuration sounds, as text.
func describe(value: Variant) -> String:
	if value is Array:
		return "[" + ",".join(value.map(describe)) + "]"
	if not value is Object:
		return str(value)
	var parts: Array[String] = [value.get_class()]
	if value is SynthAudioEffect:
		for name: String in ["cutoff", "resonance", "drive", "output_gain", "threshold", "mix", "delay_time", "feedback", "room_size"]:
			var p: ModulatedParameter = value.get_parameter(name)
			if p != null:
				parts.append(name + "=" + describe(p))
	elif value is EffectChain:
		parts.append(describe(value.get_effects()))
	else:
		for info: Dictionary in value.get_property_list():
			if info.usage & PROPERTY_USAGE_STORAGE and not info.name.begins_with("resource_") and info.name not in ["script", "preset", "parameters"]:
				parts.append(info.name + "=" + describe(value.get(info.name)))
	return "{" + " ".join(parts) + "}"

func check_saving(cls: String, cfg: VASynthConfiguration) -> void:
	var want := describe(cfg)
	# Runs at the same time must not share the file.
	var path := "user://preset_repair_%d.tres" % OS.get_process_id()
	var error := ResourceSaver.save(cfg, path)
	var loaded: VASynthConfiguration = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	check(cls + " survives save and load", error == OK and loaded != null and describe(loaded) == want,
			"" if loaded != null and describe(loaded) == want else "differs from %s" % want.left(200))
	DirAccess.remove_absolute(path)
	var copy: VASynthConfiguration = cfg.duplicate(true)
	check(cls + " survives duplicate", describe(copy) == want, "")

func check_all_presets() -> void:
	var classes := Array(ClassDB.get_inheriters_from_class("VASynthPreset"))
	classes.sort()
	for cls: String in classes:
		var cfg := make_cfg(cls)
		check_ranges(cls, cfg)
		check_usable(cls, cfg)
		check_length(cls, cfg)
		check_pitch_movement(cls)
		check_saving(cls, cfg)
		if cls in ONE_SHOTS:
			check_one_shot_level(cls, cfg)
			check_tap(cls, cfg)
	check_character()
	check_explosion_decay(make_cfg("ExplosionPreset"))
	check_wind_repeat(make_cfg("WindPreset"))

func _initialize() -> void:
	for spec in specs:
		var cls: String = spec.cls
		var cfg := make_cfg(cls)

		# 1. Pitch is a semitone offset, not a MIDI number. Today: base 36..84.
		var base_pitch: float = cfg.pitch_modulation.base_value
		check(cls + " pitch offset is 0", absf(base_pitch) < 0.001, "base %.2f" % base_pitch)

		# 2. The cutoff is a Hz parameter with the filter's range and lies in the intended band.
		# Today: range 0..1, base 0.3..0.7, so all three fail.
		var cutoff := cutoff_of(cfg)
		if cutoff == null:
			check(cls + " has a filter", false, "no effect 0 or no cutoff parameter")
			continue
		check(cls + " cutoff range", absf(cutoff.mod_min - 20.0) < 0.01 and absf(cutoff.mod_max - 20000.0) < 0.01,
				"range %.1f..%.1f" % [cutoff.mod_min, cutoff.mod_max])
		var points: Array[float] = [cutoff.base_value, cutoff.base_value + cutoff.mod_amount]
		if spec.bipolar:
			points.append(cutoff.base_value - cutoff.mod_amount)
		var band: Array = spec.band
		var in_band := true
		for p in points:
			if p < band[0] or p > band[1]:
				in_band = false
		check(cls + " cutoff in band", in_band, "reaches %s Hz, want %.0f..%.0f" % [str(points), band[0], band[1]])

		# 3. Audible through the whole chain at note 60. Today the three low-pass presets (bass,
		# pad, kick) sit behind a 20 Hz low-pass and are near silent (about -70 dBFS).
		var audio := SynthOfflineRenderer.render_note(cfg, 60.0, 1.0, spec.dur)
		var level := rms(audio, 0, audio.size())
		check(cls + " is audible", all_finite(audio) and level > 0.01, "rms %.4f over %.1f s" % [level, spec.dur])
		if cls == "HiHatPreset":
			check_closed_hat(cfg)

		# 4. Pitch: note 60 sounds near 261.6 Hz. Measured with the effect chain removed, so the
		# band-pass filters of lead and arp cannot hide the fundamental. Today the note comes out
		# near 1046.5 Hz (pitch clamps to +24 semitones), 4x too high.
		var window: Array = spec.pitch
		if window.is_empty():
			continue
		var bare := make_cfg(cls)
		bare.effect_chain = null
		var tone := SynthOfflineRenderer.render_note(bare, 60.0, 1.0, spec.dur)
		var f0 := estimate_f0(tone, int(float(window[0]) * SR), int(float(window[1]) * SR))
		check(cls + " pitch of note 60", absf(f0 - C4_HZ) < C4_HZ * 0.03, "%.1f Hz, want %.1f" % [f0, C4_HZ])

	check_all_presets()
	print("ALL PASS" if failures.is_empty() else "FAILED: " + ", ".join(failures))
	quit(0 if failures.is_empty() else 1)
