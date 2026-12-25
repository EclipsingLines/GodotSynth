@tool
extends RefCounted
## Everything the Look view shows of one note, computed from copies of a sound so
## that a worker thread can do it. make_version() and prepare() are for the main
## thread; run() may be called on any one thread.

const Traces := preload("sound_traces.gd")

const RATE := 44100.0
## Columns of the waveform, and columns and rows of the spectrogram.
const WAVE_COLUMNS := 800
const COLUMNS := 240
const ROWS := 96
const MIN_HZ := 30.0
const MAX_HZ := 16000.0
const FFT_SIZE := 4096
const TRACE_POINTS := 400

## Which request this is; the view drops all but its newest.
var generation := 0
var cancelled := false
## The versions to render, the present one first.
var versions: Array[Dictionary] = []


## One version of a sound and the note to show it with. "config" stays untouched.
static func make_version(config: SynthConfiguration, note: int, velocity: float, hold: float,
		seconds: float) -> Dictionary:
	return {"config": copy_of(config), "note": note, "velocity": velocity, "hold": hold,
			"seconds": seconds, "settings": settings_of(note, velocity, hold)}


static func settings_of(note: int, velocity: float, hold: float) -> String:
	return "%d %.3f %.3f" % [note, velocity, hold]


## A copy that shares nothing with the sound, not even resources saved in files of
## their own.
static func copy_of(config: SynthConfiguration) -> SynthConfiguration:
	return config.duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as SynthConfiguration


## Main thread: makes the copies that run() works on.
func prepare(version: Dictionary) -> void:
	var traced := copy_of(version.config)
	version.render_config = copy_of(version.config)
	version.trace_config = traced
	version.trace_note = SynthAnalyzer.create_trace_note(traced)
	versions.append(version)


func run() -> void:
	for version: Dictionary in versions:
		if not cancelled:
			_render(version)


func _render(version: Dictionary) -> void:
	var frames := SynthOfflineRenderer.render_note_stereo(version.render_config, version.note,
			version.velocity, version.seconds, version.hold, RATE)
	var samples := PackedFloat32Array()
	samples.resize(frames.size())
	for i in frames.size():
		var value := 0.5 * (frames[i].x + frames[i].y)
		samples[i] = value if is_finite(value) else 0.0
	if cancelled:
		return
	_outline(version, samples)
	version.spectrum = SynthAnalyzer.get_spectrum(samples, FFT_SIZE)
	version.spectrogram = SynthAnalyzer.get_spectrogram(samples, RATE, COLUMNS, ROWS, MIN_HZ, MAX_HZ)
	var skipped := PackedStringArray()
	version.traces = Traces.sample(version.trace_config, version.trace_note, version.note,
			version.velocity, version.hold, version.seconds, TRACE_POINTS, skipped)
	version.skipped = skipped
	version.done = true


## The lowest and highest sample of each column, and the peak of the whole note.
static func _outline(version: Dictionary, samples: PackedFloat32Array) -> void:
	var low := PackedFloat32Array()
	var high := PackedFloat32Array()
	low.resize(WAVE_COLUMNS)
	high.resize(WAVE_COLUMNS)
	var peak := 0.0
	var count := samples.size()
	for column in WAVE_COLUMNS:
		var from := column * count / WAVE_COLUMNS
		var to := mini(maxi((column + 1) * count / WAVE_COLUMNS, from + 1), count)
		var bottom := 0.0
		var top := 0.0
		for i in range(from, to):
			bottom = minf(bottom, samples[i])
			top = maxf(top, samples[i])
		low[column] = bottom
		high[column] = top
		peak = maxf(peak, maxf(top, -bottom))
	version.low = low
	version.high = high
	version.peak = peak
