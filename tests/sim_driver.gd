extends RefCounted
# An audio driver as CueMusicClock sees it, on a time the test moves: callbacks of `block` frames
# (in `parts` pieces), late by up to `jitter` seconds and held for a `grid` if one is given, on a
# device whose clock is `ppm` off. AudioServer mixes 512 frames at a time when the driver runs out,
# and the player's frame count moves with that. Random numbers are fixed by `seed`.

const STEP := 512

var rate := 48000.0
var block := 480
var parts := 1
var jitter := 0.002
var grid := 0.0
var ppm := 80.0
var latency := 0.0          # what the driver reports
var paused := false         # the player stands still, the driver goes on

var time := 0.0             # system time, seconds
var mixed := 0              # the player's frames
var music := CueMusicClock.new()
var transport := SynthTransport.new()

var _rng := RandomNumberGenerator.new()
var _due := 0.0             # when the next callback is due
var _next := 0.0            # when it comes
var _last := 0.0
var _taken := 0             # frames the driver has taken
var _made := 0              # frames AudioServer has mixed

func setup(p_rate: float, p_block: int, p_parts: int, p_jitter: float, p_grid: float, p_latency: float, seed_value: int) -> void:
	rate = p_rate
	block = p_block
	parts = p_parts
	jitter = p_jitter
	grid = p_grid
	latency = p_latency
	_rng.seed = seed_value
	transport.sample_rate = roundi(rate)
	transport.frame_source = func() -> int: return mixed
	music.ticks_source = func() -> int: return 1_000_000 + roundi(time * 1000000.0)
	music.mix_times_source = func() -> Vector2: return Vector2(time - _last, float(block / parts) / rate)
	music.latency_source = func() -> float: return latency
	music.mix_rate_source = func() -> float: return rate
	music.start_latency()

# The audio thread stands still: nothing is taken, and nothing is caught up later.
func stall_audio(seconds: float) -> void:
	_due += seconds
	_next += seconds

# Another mix rate, as after a change of the output device. The buffer keeps its frames.
func change_rate(p_rate: float) -> void:
	rate = p_rate

# Moves the time on, with the callbacks of that stretch.
func pass_time(seconds: float) -> void:
	time += seconds
	while _next <= time:
		_last = _next
		_taken += block
		while _made < _taken:
			_made += STEP
			if not paused:
				mixed += STEP
		_due += float(block) / (rate * (1.0 + ppm * 1.0e-6))
		var at := _due + _rng.randf() * jitter
		if grid > 0.0:
			at = ceilf(at / grid) * grid
		_next = maxf(at, _next)

# One frame of a game at `fps`, its length uneven by a tenth: the position in frames of the music.
func frame(fps: float) -> float:
	pass_time((1.0 + _rng.randf_range(-0.1, 0.1)) / fps)
	return music.raw_frame(transport, 0.0)

func free_transport() -> void:
	transport.free()
