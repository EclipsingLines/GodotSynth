## The cue function table and compiler: turns a parsed cue program into patterns.
##
## FUNCTIONS is the single source of truth for names, kinds and arities, and the
## validator reads it too. "help" and "example" go into the docs and the Cue
## dock. compile() evaluates program items in file order and
## returns the compiled lets, states, layers, stingers, transitions, params and binds.
class_name CueLib extends RefCounted

const FUNCTIONS: Dictionary = {
	"s": {"kind": "constructor", "min_args": 1, "max_args": 1, "arg_kinds": ["string"], "also_method": true,
		"help": "Plays instruments of the catalog by name.", "example": "s(\"kick ~ snare ~\")"},
	"n": {"kind": "constructor", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"], "also_method": true,
		"help": "Numbers: scale degrees with scale(), else semitones from C4.", "example": "n(\"0 2 4\").scale(\"C:minor\")"},
	"note": {"kind": "constructor", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"], "also_method": true,
		"help": "Notes by name or MIDI number.", "example": "note(\"c4 e4 g4\").s(\"pad\")"},
	"stack": {"kind": "constructor", "min_args": 1, "max_args": -1, "arg_kinds": ["pattern"],
		"help": "Plays the patterns at the same time.", "example": "stack(s(\"kick\"), s(\"hat*4\"))"},
	"cat": {"kind": "constructor", "min_args": 1, "max_args": -1, "arg_kinds": ["pattern"],
		"help": "Plays one pattern per cycle, in turn.", "example": "cat(s(\"kick\"), s(\"snare\"))"},
	"seq": {"kind": "constructor", "min_args": 1, "max_args": -1, "arg_kinds": ["pattern"],
		"help": "Squeezes the patterns into one cycle, one after another.", "example": "seq(s(\"kick\"), s(\"snare\"))"},
	"silence": {"kind": "constructor", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "A pattern with no events.", "example": "cat(s(\"kick\"), silence)"},
	"run": {"kind": "constructor", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "The numbers 0 to the count minus one, in one cycle.", "example": "n(run(4)).scale(\"C:major\")"},
	"game": {"kind": "constructor", "min_args": 1, "max_args": 1, "arg_kinds": ["string"],
		"help": "The current value of a game param.", "example": "s(\"hat*4\").gain(game(\"danger\"))"},
	"sine": {"kind": "signal", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "A sine wave from 0 to 1, one period per cycle.", "example": "s(\"hat*8\").gain(sine.range(0.3, 1))"},
	"saw": {"kind": "signal", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "A rising ramp from 0 to 1, once per cycle.", "example": "s(\"hat*8\").gain(saw)"},
	"tri": {"kind": "signal", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "A triangle wave from 0 to 1, one period per cycle.", "example": "s(\"hat*8\").gain(tri.slow(2))"},
	"square": {"kind": "signal", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "0 for half a cycle, then 1.", "example": "s(\"hat*8\").gain(square.range(0.4, 1))"},
	"rand": {"kind": "signal", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "A seeded random value from 0 to 1.", "example": "s(\"hat*8\").gain(rand.range(0.4, 1))"},
	"perlin": {"kind": "signal", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "Smooth seeded noise from 0 to 1.", "example": "s(\"pad\").lpf(perlin.range(400, 2000))"},
	"irand": {"kind": "signal", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "A seeded random whole number below the count.", "example": "n(irand(8).segment(4)).scale(\"C:minor\")"},
	"fast": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Speeds the pattern up by the factor.", "example": "s(\"hat\").fast(4)"},
	"slow": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Slows the pattern down by the factor.", "example": "n(\"0 2 4 6\").scale(\"C:minor\").slow(2)"},
	"early": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Shifts the pattern earlier, in cycles.", "example": "s(\"snare\").early(0.25)"},
	"late": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Shifts the pattern later, in cycles.", "example": "s(\"snare\").late(0.25)"},
	"ply": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Repeats every event inside its own time.", "example": "s(\"kick snare\").ply(2)"},
	"iter": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Starts one step later each cycle, over this many steps.", "example": "n(\"0 1 2 3\").scale(\"C:minor\").iter(4)"},
	"segment": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Samples the pattern this many times per cycle.", "example": "n(sine.range(0, 7).segment(8)).scale(\"C:minor\")"},
	"rev": {"kind": "method", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "Plays each cycle backwards.", "example": "n(\"0 2 4 7\").scale(\"C:minor\").rev()"},
	"palindrome": {"kind": "method", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "Plays forwards and backwards in turn.", "example": "n(\"0 2 4 7\").scale(\"C:minor\").palindrome()"},
	"range": {"kind": "method", "min_args": 2, "max_args": 2, "arg_kinds": ["numeric", "numeric"],
		"help": "Maps a 0..1 signal onto the range from low to high.", "example": "sine.range(200, 2000)"},
	"struct": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Takes the rhythm from another pattern: its events that are not 0.", "example": "note(\"c3\").struct(\"1 0 1 1\")"},
	"mask": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Silences the pattern where the mask is 0.", "example": "s(\"hat*8\").mask(\"<1 0>\")"},
	"euclid": {"kind": "method", "min_args": 2, "max_args": 2, "arg_kinds": ["numeric", "numeric"],
		"help": "Spreads the hits evenly over the steps.", "example": "s(\"kick\").euclid(3, 8)"},
	"euclidRot": {"kind": "method", "min_args": 3, "max_args": 3, "arg_kinds": ["numeric", "numeric", "numeric"],
		"help": "euclid(), rotated left by some steps.", "example": "s(\"kick\").euclidRot(3, 8, 2)"},
	"degrade": {"kind": "method", "min_args": 0, "max_args": 0, "arg_kinds": [],
		"help": "Drops about half the events, seeded.", "example": "s(\"hat*8\").degrade()"},
	"degradeBy": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Drops events with this probability, seeded.", "example": "s(\"hat*8\").degradeBy(0.3)"},
	"sometimesBy": {"kind": "method", "min_args": 2, "max_args": 2, "arg_kinds": ["numeric", "transform"],
		"help": "Applies the transform to events with this probability.", "example": "s(\"hat*8\").sometimesBy(0.2, fast(2))"},
	"someCyclesBy": {"kind": "method", "min_args": 2, "max_args": 2, "arg_kinds": ["numeric", "transform"],
		"help": "Applies the transform in a cycle with this probability.", "example": "n(\"0 2 4\").scale(\"C:minor\").someCyclesBy(0.3, rev())"},
	"sometimes": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Applies the transform to about half the events.", "example": "s(\"hat*8\").sometimes(fast(2))"},
	"often": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Applies the transform to about 75 % of the events.", "example": "s(\"hat*8\").often(gain(0.5))"},
	"rarely": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Applies the transform to about 25 % of the events.", "example": "s(\"hat*8\").rarely(fast(2))"},
	"almostNever": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Applies the transform to about 10 % of the events.", "example": "s(\"hat*8\").almostNever(fast(2))"},
	"almostAlways": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Applies the transform to about 90 % of the events.", "example": "s(\"hat*8\").almostAlways(gain(0.5))"},
	"someCycles": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Applies the transform in about half the cycles.", "example": "n(\"0 2 4\").scale(\"C:minor\").someCycles(rev())"},
	"every": {"kind": "method", "min_args": 2, "max_args": 2, "arg_kinds": ["numeric", "transform"],
		"help": "Applies the transform in one cycle out of this many, starting with the first.", "example": "n(\"0 2 4\").scale(\"C:minor\").every(4, rev())"},
	"superimpose": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["transform"],
		"help": "Layers a transformed copy over the pattern.", "example": "n(\"0 2 4\").scale(\"C:minor\").superimpose(late(0.125))"},
	"off": {"kind": "method", "min_args": 2, "max_args": 2, "arg_kinds": ["numeric", "transform"],
		"help": "Layers a transformed copy, shifted late, over the pattern.", "example": "n(\"0 2 4\").scale(\"C:minor\").off(0.125, add(7))"},
	"scale": {"kind": "method", "min_args": 0, "max_args": 1, "arg_kinds": ["string"],
		"help": "Reads the numbers as degrees of a root:mode scale, or with no argument of the state's key.", "example": "n(\"0 2 4\").scale(\"D:dorian\")"},
	"transpose": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Moves the notes by semitones.", "example": "note(\"c4 e4\").transpose(12)"},
	"chord": {"kind": "method", "min_args": 0, "max_args": 1, "arg_kinds": ["string"],
		"help": "Reads the numbers as notes of the chord playing, or of a progression given here: 0 root, 1 third, 2 fifth, 3 the root an octave up (the seventh in a chord such as 4:dom7). Needs a key.", "example": "n(\"0 1 2 3\").chord(\"<0 3 4>\")"},
	"voiced": {"kind": "method", "min_args": 0, "max_args": 1, "arg_kinds": ["string"],
		"help": "Like chord(), with the chord's notes kept in the octave from the key's root up, so that changes move by small steps. Needs a key.", "example": "n(\"[0,1,2]\").voiced(\"<0 5 3 4>\")"},
	"add": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Adds to the numbers: scale degrees before scale(), semitones after it.", "example": "n(\"0 2 4\").add(\"<0 3>\").scale(\"C:minor\")"},
	"gain": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Loudness: multiplies the velocity.", "example": "s(\"hat*8\").gain(0.6)"},
	"velocity": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "How hard the notes are played, 0 to 1 (default 0.8).", "example": "s(\"snare\").velocity(1)"},
	"legato": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Note length, as a part of the event's time (default 1).", "example": "n(\"0 2 4\").scale(\"C:minor\").legato(0.5)"},
	"lpf": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Low-pass filter cutoff, on instruments that have it.", "example": "s(\"bass\").lpf(900)"},
	"hpf": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "High-pass filter cutoff, on instruments that have it.", "example": "s(\"hat\").hpf(6000)"},
	"lpq": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Low-pass filter resonance, on instruments that have it.", "example": "s(\"bass\").lpf(900).lpq(0.4)"},
	"attack": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Seconds the note takes to reach full level. Instruments with an envelope have it.", "example": "s(\"pad\").attack(0.05)"},
	"decay": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Seconds from full level down to the sustain level. On drums and arp it is how long the hit rings, however short the note: a longer one opens a hi-hat.", "example": "s(\"hat*4\").decay(\"0.05 0.4\")"},
	"sustain": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Level a held note stays at after the decay, 0 to 1 of the full level.", "example": "s(\"bass\").decay(0.2).sustain(0.3)"},
	"release": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Seconds the note takes to fade out after it ends.", "example": "s(\"pad\").release(0.3)"},
	"pan": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Place from left to right: 0 left, 0.5 centre (the default), 1 right. Every instrument that makes a sound has it.", "example": "s(\"hat*4\").pan(\"0.3 0.7\")"},
	"glide": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Seconds a note slides to its pitch. Only on a saved patch of yours with a mono or legato voice (no built-in instrument has it).", "example": "s(\"lead*4\").note(\"c3 c4\").legato(1.1).glide(0.08)"},
	"detune": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "Pitch offset in cents, on instruments that have it.", "example": "s(\"lead\").detune(5)"},
	"vowel": {"kind": "method", "min_args": 1, "max_args": 1, "arg_kinds": ["numeric"],
		"help": "The vowel sung: 0 a, 1 e, 2 i, 3 o, 4 u, and blends between. On saved formant sounds of yours (no built-in instrument has it).", "example": "s(\"lead*4\").vowel(\"0 4\")"},
}

const RANDOM_METHODS: Array[String] = [
	"degrade", "degradeBy", "sometimesBy", "someCyclesBy", "sometimes",
	"often", "rarely", "almostNever", "almostAlways", "someCycles",
	"every", "superimpose", "off",
]

const CONTROL_METHODS: Array[String] = [
	"gain", "velocity", "legato", "lpf", "hpf", "lpq", "attack", "decay",
	"sustain", "release", "pan", "glide", "detune", "vowel",
]

## Method names that stay free for a cue's own names, which could use them before the
## method existed.
const FREE_NAMES: Array[String] = ["vowel", "chord", "voiced"]

## The methods that read the numbers as notes of a chord.
const CHORD_METHODS: Array[String] = ["chord", "voiced"]

## Where chord() reads from: the progression given to it, the chords of the state the line belongs
## to, or, in a stinger, those of the state playing.
enum ChordsOf { ARGUMENT, STATE, PLAYING }

## The margin of a layer without one, as a part of its param's range.
const DEFAULT_MARGIN := 0.05
## Where the random sites of chords are counted from.
const CHORD_SITES := 1 << 20

## A twentieth of the range, but no more than the param has behind the threshold, so that
## "danger > 0" goes off again at 0.
static func default_margin(lo: float, hi: float, threshold: float, above: bool) -> float:
	return clampf(threshold - lo if above else hi - threshold, 0.0, DEFAULT_MARGIN * (hi - lo))

## Whether a layer with "> threshold" ([param above]) or "< threshold" is on at [param value]: on
## past the threshold, and off only when back at the threshold less the margin. "Back at" allows
## for rounding, as 0.3 - 0.1 is a little below 0.2.
static func layer_is_on(above: bool, threshold: float, margin: float, value: float, was_on: bool) -> bool:
	if value > threshold if above else value < threshold:
		return true
	var slack := 1.0e-6 * maxf(absf(threshold), margin)
	return was_on and (value > threshold - margin + slack if above else value < threshold + margin - slack)

## The transition rule for a change from state [param from] to [param to], among nodes or compiled
## entries with "from" and "to": the one written for the pair, else the one from "*", else {}.
static func find_rule(transitions: Array, from: String, to: String) -> Dictionary:
	var fallback: Dictionary = {}
	for entry: Variant in transitions:
		if not (entry is Dictionary):
			continue
		var rule: Dictionary = entry
		if String(rule["to"]) != to:
			continue
		if String(rule["from"]) == from:
			return rule
		if fallback.is_empty() and String(rule["from"]) == "*":
			fallback = rule
	return fallback

static func has_function(name: String) -> bool:
	return FUNCTIONS.has(name)

## What "duck" dips to and how many bars it takes back up when the cue does not say.
const DUCK_TO := 0.4
const DUCK_OVER := 0.25

## `seed` applies when the program has no seed line; with `force_seed` it wins over that line.
## With `sources`, every event says where in the text it comes from (CueHap.from).
static func compile(program_ast: Dictionary, seed: int, force_seed: bool = false, sources: bool = false) -> Dictionary:
	var items: Array = program_ast.get("items", [])
	var seed_value := seed
	for item: Variant in items:
		if not force_seed and item is Dictionary and String(item.get("type", "")) == "seed":
			seed_value = int(item.get("value", seed_value))

	# "key" is the one in effect where an expression is compiled, what scale() without an argument
	# reads. A let that reads it is "keyed": compiled once more for each other key it is used in.
	# "chords" is the same for chord() without one, and a let that reads them is also "chorded".
	var file_key := ""
	var state_keys: Dictionary = {}
	var file_chords: Variant = null
	for item: Variant in items:
		if not (item is Dictionary):
			continue
		match String(item.get("type", "")):
			"key":
				file_key = String(item["text"])
			"chords":
				file_chords = item
	for item: Variant in items:
		if item is Dictionary and String(item.get("type", "")) == "state":
			var own: Variant = item.get("key")
			state_keys[String(item.get("name", ""))] = String(own["text"]) if own != null else file_key

	var tuning: SynthTuning = null
	var tuning_errors: Array = []
	for item: Variant in items:
		if item is Dictionary and String(item.get("type", "")) == "tuning":
			var built := CueTuning.build(item, file_key)
			tuning = built["tuning"]
			if tuning == null:
				tuning_errors.append({"code": "E_TUNING", "message": built["error"],
						"line": int(item.get("line", 0)), "col": int(item.get("col", 0))})

	var chords: Dictionary = {}   # state -> the pattern of its chords, each [degree, colour]
	var chord_sites := CHORD_SITES
	var shared_chords: CuePattern = null
	if file_chords != null:
		chord_sites += 1
		shared_chords = _chords(file_chords, seed_value, chord_sites, sources)
	for item: Variant in items:
		if not (item is Dictionary) or String(item.get("type", "")) != "state":
			continue
		if (item as Dictionary).has("chords"):
			chord_sites += 1
			chords[String(item.get("name", ""))] = _chords(item["chords"], seed_value, chord_sites, sources)
		elif shared_chords != null:
			chords[String(item.get("name", ""))] = shared_chords

	var ctx := {"seed": seed_value, "site_counter": 0, "lets": {}, "errors": [],
			"key": file_key, "chords": shared_chords, "stinger": false,
			"keyed": false, "chorded": false, "keyed_lets": {}, "sources": sources}
	var lets: Dictionary = {}
	var states: Dictionary = {}
	var named: Dictionary = {}   # state -> Array of its named layers
	var sections: Dictionary = {}   # state -> {"intro"/"outro": {bars, pattern}}
	var stingers: Dictionary = {}
	var transitions: Array = []
	var params: Dictionary = {}
	var binds: Array = []
	var rules: Array = []   # in file order
	var ducks: Array = []
	var holds: Dictionary = {}   # state -> the bars it stays at least
	var tempos: Dictionary = {}   # state -> its own tempo in BPM
	var tempo_bind: Variant = null
	var tempo := {"bpm": 120.0, "beats": 4, "unit": 4}

	for item: Variant in items:
		if not (item is Dictionary):
			continue
		var node: Dictionary = item
		match String(node.get("type", "")):
			"seed":
				pass
			"tempo":
				tempo = {
					"bpm": _num(node.get("bpm"), 120.0),
					"beats": int(node.get("beats", 4)),
					"unit": int(node.get("unit", 4)),
				}
			"let":
				var name := String(node.get("name", ""))
				var first_site := int(ctx["site_counter"])
				ctx["keyed"] = false
				ctx["chorded"] = false
				var value := _eval(node.get("expr", {}), ctx)
				if ctx["keyed"]:
					var keyed := {"node": node.get("expr", {}), "site": first_site, "chorded": ctx["chorded"], "by_key": {}}
					keyed["by_key"][_let_variant(keyed, ctx)] = value
					ctx["keyed_lets"][name] = keyed
				ctx["lets"][name] = value
				lets[name] = value
			"param":
				var name := String(node.get("name", ""))
				var lo := _num(node.get("lo"), 0.0)
				var hi := _num(node.get("hi"), 1.0)
				var default_value := _num(node.get("default"), lo)
				params[name] = {"lo": lo, "hi": hi, "default": default_value}
			"state":
				var name := String(node.get("name", ""))
				ctx["key"] = state_keys[name]
				ctx["chords"] = chords.get(name)
				states[name] = _layer_stack(node.get("layers", []), ctx)
				if node.has("hold"):
					holds[name] = float(node["hold"])
				if node.has("tempo"):
					tempos[name] = float(node["tempo"])
				var blocks: Array = []
				for block: Dictionary in node.get("blocks", []):
					blocks.append({
						"name": String(block["name"]),
						"group": name + "#" + String(block["name"]),
						"param": String(block["param"]),
						"above": bool(block["above"]),
						"threshold": float(block["threshold"]),
						"margin": _nullable_float(block.get("margin")),
						"fade": _num(block.get("fade"), 0.0),
						"pattern": _layer_stack(block["lines"], ctx),
					})
				if not blocks.is_empty():
					named[name] = blocks
				# After the layers, so that adding one changes no random choice of the state's lines.
				for section: Dictionary in node.get("sections", []):
					if not sections.has(name):
						sections[name] = {}
					sections[name][String(section["kind"])] = {
						"bars": int(section["bars"]),
						"pattern": _layer_stack(section["lines"], ctx),
					}
				ctx["key"] = file_key
				ctx["chords"] = shared_chords
			"stinger":
				var name := String(node.get("name", ""))
				ctx["stinger"] = true
				var pattern := _eval(node.get("expr", {}), ctx)
				ctx["stinger"] = false
				if not (pattern is CuePattern):
					_error(ctx, node.get("expr"), "E_KIND", "stinger must be a pattern")
					pattern = CuePattern.silence()
				stingers[name] = {
					"pattern": CuePattern.cached(pattern),
					"quant": _quant(node.get("quant"), "beat", 1),
					"len": _num(node.get("len"), 1.0),
				}
			"transition":
				var fill: Variant = null
				var fill_node: Variant = node.get("fill")
				if fill_node != null:
					# A fill is heard from the switch on: it plays in the key of where it leads.
					ctx["key"] = state_keys.get(String(node.get("to", "")), file_key)
					ctx["chords"] = chords.get(String(node.get("to", "")), shared_chords)
					fill = _eval(fill_node, ctx)
					ctx["key"] = file_key
					ctx["chords"] = shared_chords
					if not (fill is CuePattern):
						_error(ctx, fill_node, "E_KIND", "transition fill must be a pattern")
						fill = null
					else:
						fill = CuePattern.cached(fill)
				transitions.append({
					"from": String(node.get("from", "*")),
					"to": String(node.get("to", "")),
					"quant": _quant(node.get("quant"), "bar", 1),
					"fade": _num(node.get("fade"), 0.0),
					"sync": bool(node.get("sync", false)),
					"glide": _num(node.get("glide"), 0.0),
					"skip_outro": bool(node.get("skip_outro", false)),
					"fill": fill,
				})
				if node.has("stop"):
					transitions.back()["stop"] = _num(node["stop"], 0.0)
				if node.has("stutter"):
					transitions.back()["stutter"] = _num(node["stutter"], 0.0)
					transitions.back()["into"] = int(_num(node.get("into"), 0.0))
			"rule":
				rules.append({
					"param": String(node["param"]),
					"above": bool(node["above"]),
					"threshold": float(node["threshold"]),
					"for": _num(node.get("for"), 0.0),
					"from": String(node["from"]),
					"to": String(node["to"]),
					"line": int(node["line"]),
				})
			"after":
				var targets: Array = []
				for target: Dictionary in node["targets"]:
					targets.append({"to": String(target["to"]), "weight": _num(target.get("weight"), 1.0)})
				# In the same list as the "when" rules: the first in file order that applies wins.
				rules.append({"after": float(node["bars"]), "from": String(node["from"]),
						"targets": targets, "line": int(node["line"])})
			"duck":
				ducks.append({
					"target": String(node["target"]),
					"trigger": String(node["trigger"]),
					"to": _num(node.get("to"), DUCK_TO),
					"over": _num(node.get("over"), DUCK_OVER),
				})
			"tempo_bind":
				tempo_bind = {"param": String(node["param"]), "lo": float(node["lo"]), "hi": float(node["hi"])}
			"bind":
				binds.append({
					"inst": String(node.get("inst", "")),
					"control": String(node.get("control", "")),
					"param": String(node.get("param", "")),
					"lo": _nullable_float(node.get("lo")),
					"hi": _nullable_float(node.get("hi")),
				})

	# A margin that is not written depends on the param's range, wherever it is declared.
	for blocks: Array in named.values():
		for block: Dictionary in blocks:
			if block["margin"] == null:
				var range_of: Dictionary = params.get(block["param"], {"lo": 0.0, "hi": 1.0})
				block["margin"] = default_margin(range_of["lo"], range_of["hi"], block["threshold"], block["above"])

	return {
		"lets": lets,
		"states": states,
		"layers": named,
		"sections": sections,
		"stingers": stingers,
		"transitions": transitions,
		"params": params,
		"binds": binds,
		"rules": rules,
		"ducks": ducks,
		"holds": holds,
		"tempos": tempos,
		"tempo_bind": tempo_bind,
		"key": file_key,
		"keys": state_keys,
		"chords": chords,
		"tempo": tempo,
		"seed": seed_value,
		"tuning": tuning,
		"errors": (ctx["errors"] as Array) + tuning_errors,
	}

# Chords take random sites of their own, so that adding them changes nothing else.
static func _chords(node: Dictionary, seed_value: int, site: int, sources: bool) -> CuePattern:
	return CueMiniCompiler.compile(node["expr"].get("mini", {}), _chord_atom, seed_value, site,
			_text_at(node["expr"], sources))

# Where the text of a string node starts, after its quote; zero where sources are not asked for.
static func _text_at(node: Dictionary, sources: bool) -> Vector2i:
	return Vector2i(int(node.get("line", 0)), int(node.get("col", 0)) + 1) if sources else Vector2i.ZERO

static func _layer_stack(lines: Array, ctx: Dictionary) -> CuePattern:
	var patterns: Array[CuePattern] = []
	for line: Variant in lines:
		var value := _eval(line, ctx)
		if value is CuePattern:
			patterns.append(CuePattern.cached(value))
		else:
			_error(ctx, line, "E_KIND", "state layer must be a pattern")
	return CuePattern.stack(patterns)

static func _num(v: Variant, default_value: float) -> float:
	if v is Dictionary:
		return float((v as Dictionary).get("value", default_value))
	if v is int or v is float:
		return float(v)
	return default_value

static func _nullable_float(v: Variant) -> Variant:
	if v == null:
		return null
	return _num(v, 0.0)

static func _quant(v: Variant, default_kind: String, default_count: int) -> Dictionary:
	if v is Dictionary:
		var node: Dictionary = v
		return {"kind": String(node.get("kind", default_kind)), "count": int(node.get("count", default_count))}
	return {"kind": default_kind, "count": default_count}

static func _next_site(ctx: Dictionary) -> int:
	ctx["site_counter"] = int(ctx["site_counter"]) + 1
	return int(ctx["site_counter"])

static func _error(ctx: Dictionary, node: Variant, code: String, message: String) -> void:
	var line := 0
	var col := 0
	if node is Dictionary:
		line = int((node as Dictionary).get("line", 0))
		col = int((node as Dictionary).get("col", 0))
	ctx["errors"].append({"code": code, "message": message, "line": line, "col": col})

static func _eval(node: Variant, ctx: Dictionary) -> Variant:
	if not (node is Dictionary):
		_error(ctx, node, "E_KIND", "expected an expression")
		return CuePattern.silence()
	var expr: Dictionary = node
	match String(expr.get("type", "")):
		"number":
			return CuePattern.pure(float(expr.get("value", 0.0)))
		"string":
			var site := _next_site(ctx)
			return CueMiniCompiler.compile(expr.get("mini", {}), _default_atom, int(ctx["seed"]), site,
					_text_at(expr, ctx["sources"]))
		"name":
			return _eval_name(expr, ctx)
		"call":
			return _eval_call(expr, ctx)
		_:
			_error(ctx, expr, "E_KIND", "unsupported expression")
			return CuePattern.silence()

# What a keyed let was compiled for, where `ctx` uses it.
static func _let_variant(keyed: Dictionary, ctx: Dictionary) -> String:
	var chords: CuePattern = ctx["chords"]
	if not keyed["chorded"] or chords == null:
		return ctx["key"]
	return "%s %d %s" % [ctx["key"], chords.get_instance_id(), ctx["stinger"]]

static func _eval_name(node: Dictionary, ctx: Dictionary) -> Variant:
	var name := String(node.get("name", ""))
	var let_value: Dictionary = ctx["lets"]
	if let_value.has(name):
		var keyed: Variant = ctx["keyed_lets"].get(name)
		if keyed == null:
			return let_value[name]
		ctx["keyed"] = true
		if keyed["chorded"]:
			ctx["chorded"] = true
		var by_key: Dictionary = keyed["by_key"]
		var key := _let_variant(keyed, ctx)
		if not by_key.has(key):
			# Compiled again from the same random site, so that only the notes differ.
			var site := int(ctx["site_counter"])
			ctx["site_counter"] = keyed["site"]
			by_key[key] = _eval(keyed["node"], ctx)
			ctx["site_counter"] = site
		return by_key[key]
	if not FUNCTIONS.has(name):
		_error(ctx, node, "E_UNKNOWN_FUNCTION", "unknown function '" + name + "'")
		return CuePattern.silence()
	var call := {
		"type": "call",
		"name": name,
		"args": [],
		"receiver": null,
		"line": int(node.get("line", 0)),
		"col": int(node.get("col", 0)),
	}
	return _eval_call(call, ctx)

static func _eval_call(node: Dictionary, ctx: Dictionary) -> Variant:
	var name := String(node.get("name", ""))
	if not FUNCTIONS.has(name):
		_error(ctx, node, "E_UNKNOWN_FUNCTION", "unknown function '" + name + "'")
		return CuePattern.silence()
	var entry: Dictionary = FUNCTIONS[name]
	var args: Array = node.get("args", [])
	var count := args.size()
	var min_args := int(entry.get("min_args", 0))
	var max_args := int(entry.get("max_args", 0))
	if count < min_args or (max_args != -1 and count > max_args):
		_error(ctx, node, "E_ARITY", "wrong number of arguments for '" + name + "'")
		return CuePattern.silence()

	var site := _next_site(ctx)
	var receiver: Variant = null
	if node.get("receiver") != null:
		receiver = _eval(node.get("receiver"), ctx)
	var argv := _eval_args(name, args, ctx)
	if name == "scale" and count == 0:
		# The site the string would have taken: scale() then sounds exactly like the key written out.
		_next_site(ctx)
		ctx["keyed"] = true
		argv = [CuePattern.pure(ctx["key"])]
	elif CHORD_METHODS.has(name):
		# Taken now: ctx goes on to other states, and this may be a transform applied later.
		ctx["keyed"] = true
		if count == 0:
			ctx["chorded"] = true
			var chords: CuePattern = ctx["chords"]
			argv = [chords if chords != null else CuePattern.silence(), ctx["key"],
					ChordsOf.PLAYING if ctx["stinger"] else ChordsOf.STATE]
		else:
			argv = [argv[0], ctx["key"], ChordsOf.ARGUMENT]

	var kind := String(entry.get("kind", ""))
	if receiver == null:
		if kind == "method":
			var captured_name := name
			var captured_argv := argv
			var captured_ctx := ctx
			var captured_site := site
			return func(p: CuePattern) -> CuePattern:
				return _apply(captured_name, p, captured_argv, captured_ctx, captured_site)
		return _construct(name, argv, ctx, site)

	if receiver is CuePattern:
		if kind == "method" or bool(entry.get("also_method", false)):
			return _apply(name, receiver, argv, ctx, site)
		_error(ctx, node, "E_KIND", "'" + name + "' is not a method")
		return CuePattern.silence()

	if receiver is Callable:
		if kind == "method" or bool(entry.get("also_method", false)):
			var receiver_transform: Callable = receiver
			var captured_name := name
			var captured_argv := argv
			var captured_ctx := ctx
			var captured_site := site
			return func(p: CuePattern) -> CuePattern:
				return _apply(captured_name, receiver_transform.call(p), captured_argv, captured_ctx, captured_site)
		_error(ctx, node, "E_KIND", "'" + name + "' cannot follow a transform")
		return CuePattern.silence()

	_error(ctx, node, "E_KIND", "invalid receiver for '" + name + "'")
	return CuePattern.silence()

static func _eval_args(name: String, args: Array, ctx: Dictionary) -> Array:
	var entry: Dictionary = FUNCTIONS[name]
	var kinds: Array = entry.get("arg_kinds", [])
	var out: Array = []
	for i in args.size():
		var kind := "numeric"
		if not kinds.is_empty():
			kind = String(kinds[mini(i, kinds.size() - 1)])
		out.append(_eval_arg(name, args[i], kind, ctx))
	return out

static func _eval_arg(name: String, node: Variant, kind: String, ctx: Dictionary) -> Variant:
	if name == "s" or name == "n" or name == "note":
		return _control_arg_pattern(name, node, ctx)
	if CONTROL_METHODS.has(name):
		return _control_arg_pattern(name, node, ctx)
	if name == "struct" or name == "mask":
		return _bool_arg(node, ctx)
	if name == "game":
		_next_site(ctx)
		return _game_arg(node, ctx)
	if name == "scale":
		return _scale_arg(node, ctx)
	if CHORD_METHODS.has(name):
		return _string_pattern(node, ctx, _chord_atom)
	if kind == "numeric":
		return _numeric_arg(node, ctx)
	if kind == "pattern":
		return _eval_pattern(node, ctx)
	if kind == "transform":
		return _eval_transform(node, ctx)
	if node is Dictionary and String((node as Dictionary).get("type", "")) == "string":
		return _string_pattern(node, ctx, _default_atom)
	return _eval_pattern(node, ctx)

static func _eval_pattern(node: Variant, ctx: Dictionary) -> CuePattern:
	var value := _eval(node, ctx)
	if value is CuePattern:
		return value
	_error(ctx, node, "E_KIND", "expected a pattern")
	return CuePattern.silence()

static func _eval_transform(node: Variant, ctx: Dictionary) -> Callable:
	var value := _eval(node, ctx)
	if value is Callable:
		return value
	_error(ctx, node, "E_KIND", "expected a transform")
	return func(p: CuePattern) -> CuePattern: return p

static func _string_pattern(node: Variant, ctx: Dictionary, atom_fn: Callable) -> CuePattern:
	if not (node is Dictionary):
		_error(ctx, node, "E_KIND", "expected a string")
		return CuePattern.silence()
	var expr: Dictionary = node
	if String(expr.get("type", "")) != "string":
		return _eval_pattern(expr, ctx)
	var site := _next_site(ctx)
	return CueMiniCompiler.compile(expr.get("mini", {}), atom_fn, int(ctx["seed"]), site, _text_at(expr, ctx["sources"]))

static func _numeric_arg(node: Variant, ctx: Dictionary) -> Variant:
	if node is Dictionary:
		var expr: Dictionary = node
		var node_type := String(expr.get("type", ""))
		if node_type == "number":
			return float(expr.get("value", 0.0))
		if node_type == "string":
			var atom := _single_atom(expr.get("mini", {}))
			if not atom.is_empty() and String(atom.get("text", "")).is_valid_float():
				_next_site(ctx)
				return float(String(atom.get("text", "")))
			var site := _next_site(ctx)
			return CueMiniCompiler.compile(expr.get("mini", {}), _numeric_atom, int(ctx["seed"]), site,
					_text_at(expr, ctx["sources"]))
	var value := _eval(node, ctx)
	if value is CuePattern:
		return value
	_error(ctx, node, "E_KIND", "expected a number or pattern")
	return CuePattern.silence()

static func _bool_arg(node: Variant, ctx: Dictionary) -> CuePattern:
	if node is Dictionary and String((node as Dictionary).get("type", "")) == "string":
		return _string_pattern(node, ctx, _bool_atom)
	return _eval_pattern(node, ctx)

static func _control_arg_pattern(key: String, node: Variant, ctx: Dictionary) -> CuePattern:
	var value: Variant = null
	if node is Dictionary and String((node as Dictionary).get("type", "")) == "string":
		value = _string_pattern(node, ctx, _control_atom_fn(key))
	else:
		value = _eval(node, ctx)
	if not (value is CuePattern):
		_error(ctx, node, "E_KIND", "expected a value pattern for '" + key + "'")
		return CuePattern.silence()
	var inner: CuePattern = value
	var wrap := func(v: Variant) -> Variant:
		if v is Dictionary:
			return v
		return {key: v}
	var out := inner.fmap(wrap)
	# A constant stays one, so app_left() need not query it. The controls only
	# read the value, so every event can be given the same one.
	if inner.is_constant:
		out.is_constant = true
		out.constant = wrap.call(inner.constant)
	return out

static func _scale_arg(node: Variant, ctx: Dictionary) -> CuePattern:
	if node is Dictionary and String((node as Dictionary).get("type", "")) == "string":
		return _string_pattern(node, ctx, _scale_atom)
	return _eval_pattern(node, ctx)

static func _game_arg(node: Variant, ctx: Dictionary) -> String:
	if node is Dictionary:
		var expr: Dictionary = node
		if String(expr.get("type", "")) == "string":
			var atom := _single_atom(expr.get("mini", {}))
			return String(atom.get("text", ""))
		if String(expr.get("type", "")) == "name":
			return String(expr.get("name", ""))
	_error(ctx, node, "E_KIND", "game expects a parameter name")
	return ""

static func _control_atom_fn(key: String) -> Callable:
	match key:
		"s":
			return _s_atom
		"n":
			return _n_atom
		"note":
			return _note_atom
	return func(a: Dictionary) -> Variant: return _generic_control_atom(a, key)

static func _default_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	if text.is_valid_float():
		return text.to_float()
	return text

static func _numeric_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	if not text.is_valid_float():
		return null
	return text.to_float()

# A chord such as "4" or "4:dom7" as [degree, colour], read once when the cue is compiled.
static func _chord_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	var colour := String(a.get("suffix", ""))
	if not text.is_valid_float() or not CueTheory.CHORD_COLOURS.has(colour):
		return null
	return [floori(text.to_float()), colour]

static func _bool_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	if text == "0" or text == "f" or text == "false":
		return false
	if text.is_valid_float():
		return text.to_float() != 0.0
	return true

static func _scale_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	var suffix := String(a.get("suffix", ""))
	if suffix.is_empty():
		return text
	return text + ":" + suffix

static func _s_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	var value := {"s": text}
	var suffix := String(a.get("suffix", ""))
	if suffix.is_valid_int():
		value["n"] = CueMini.to_int_clamped(suffix)
	return value

static func _n_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	if not text.is_valid_float():
		return null
	return {"n": text.to_float()}

static func _note_atom(a: Dictionary) -> Variant:
	var text := String(a.get("text", ""))
	if text.is_valid_float():
		return {"note": text.to_float()}
	var midi := CueTheory.note_to_midi(text)
	if midi < 0:
		return null
	return {"note": midi}

static func _generic_control_atom(a: Dictionary, key: String) -> Variant:
	var text := String(a.get("text", ""))
	if not text.is_valid_float():
		return null
	return {key: text.to_float()}

static func _single_atom(mini_ast: Variant) -> Dictionary:
	var atoms: Array = []
	_collect_atoms(mini_ast, atoms)
	if atoms.size() != 1:
		return {}
	return atoms[0]

static func _collect_atoms(node: Variant, out: Array) -> void:
	if node is Dictionary:
		var d: Dictionary = node
		if String(d.get("type", "")) == "atom":
			out.append(d)
		for key: Variant in d.keys():
			if String(key) == "col":
				continue
			_collect_atoms(d[key], out)
	elif node is Array:
		for item: Variant in node:
			_collect_atoms(item, out)

static func _construct(name: String, argv: Array, ctx: Dictionary, site: int) -> CuePattern:
	match name:
		"s", "n", "note":
			return _as_pattern(argv[0])
		"stack":
			return CuePattern.stack(_patterns(argv))
		"cat":
			return CuePattern.cat(_patterns(argv))
		"seq":
			return CuePattern.seq(_patterns(argv))
		"silence":
			return CuePattern.silence()
		"run":
			if argv[0] is CuePattern:
				var count_pat: CuePattern = argv[0]
				return CuePattern.patternify_inner(count_pat, func(v: Variant) -> CuePattern:
					return _run_pattern(floori(CuePattern.to_number(v))))
			return _run_pattern(floori(float(argv[0])))
		"game":
			return _game_pattern(String(argv[0]))
		"sine":
			return CueSignals.sine()
		"saw":
			return CueSignals.saw()
		"tri":
			return CueSignals.tri()
		"square":
			return CueSignals.square()
		"rand":
			return CueSignals.rand(int(ctx["seed"]), site)
		"perlin":
			return CueSignals.perlin(int(ctx["seed"]), site)
		"irand":
			if argv[0] is CuePattern:
				var k_pat: CuePattern = argv[0]
				var seed := int(ctx["seed"])
				return CuePattern.patternify_inner(k_pat, func(v: Variant) -> CuePattern:
					return CueSignals.irand(floori(CuePattern.to_number(v)), seed, site))
			return CueSignals.irand(floori(float(argv[0])), int(ctx["seed"]), site)
	_error(ctx, null, "E_UNKNOWN_FUNCTION", "cannot construct '" + name + "'")
	return CuePattern.silence()

static func _patterns(argv: Array) -> Array[CuePattern]:
	var out: Array[CuePattern] = []
	for v: Variant in argv:
		if v is CuePattern:
			out.append(v)
	return out

static func _as_pattern(v: Variant) -> CuePattern:
	if v is CuePattern:
		return v
	return CuePattern.silence()

static func _run_pattern(k: int) -> CuePattern:
	if k <= 0:
		return CuePattern.silence()
	var pats: Array[CuePattern] = []
	for i in k:
		pats.append(CuePattern.pure(float(i)))
	return CuePattern.seq(pats)

static func _game_pattern(param_name: String) -> CuePattern:
	var q := func(state: Dictionary) -> Array[CueHap]:
		var controls: Dictionary = state.get("controls", {})
		var params: Dictionary = controls.get("params", {})
		var value := float(params.get(param_name, 0.0))
		# For CuePlayer: a change of a param that no query has read leaves its preview standing.
		if controls.has("read"):
			controls["read"][param_name] = true
		var span: CueSpan = state["span"]
		var out: Array[CueHap] = []
		out.append(CueHap.make(null, span, value))
		return out
	return CuePattern.new(q)

static func _apply(name: String, recv: CuePattern, argv: Array, ctx: Dictionary, site: int) -> CuePattern:
	if RANDOM_METHODS.has(name):
		return _apply_random(name, recv, argv, ctx, site)
	match name:
		"fast":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern: return r.fast(f))
		"slow":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern: return r.slow(f))
		"early":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern: return r.early(f))
		"late":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern: return r.late(f))
		"segment":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern: return r.segment(f))
		"ply":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern:
				return r.ply(floori(f.to_float())))
		"iter":
			return _time(recv, argv[0], func(r: CuePattern, f: CueFrac) -> CuePattern:
				return r.iter(floori(f.to_float())))
		"rev":
			return recv.rev()
		"palindrome":
			return recv.palindrome()
		"struct":
			return recv.struct(_as_pattern(argv[0]))
		"mask":
			return recv.mask(_as_pattern(argv[0]))
		"euclid":
			return _euclid_apply(recv, argv[0], argv[1], 0.0)
		"euclidRot":
			return _euclid_apply(recv, argv[0], argv[1], argv[2])
		"range":
			return _range_apply(recv, argv[0], argv[1])
		"s", "n", "note":
			return _apply_control(recv, argv[0], name)
		"scale":
			return _scale_apply(recv, _as_pattern(argv[0]))
		"chord", "voiced":
			return _chord_apply(recv, argv[0], argv[1], argv[2], name == "voiced")
		"transpose":
			return _transpose_apply(recv, argv[0], false)
		"add":
			return _transpose_apply(recv, argv[0], true)
	if CONTROL_METHODS.has(name):
		return _apply_control(recv, argv[0], name)
	_error(ctx, null, "E_UNKNOWN_FUNCTION", "unsupported method '" + name + "'")
	return recv

static func _apply_random(name: String, recv: CuePattern, argv: Array, ctx: Dictionary, site: int) -> CuePattern:
	var seed := int(ctx["seed"])
	match name:
		"degrade":
			return recv.degrade_by(0.5, seed, site)
		"degradeBy":
			var p: Variant = argv[0]
			if p is CuePattern:
				var p_pat: CuePattern = p
				return CuePattern.patternify_inner(p_pat, func(v: Variant) -> CuePattern:
					return recv.degrade_by(CuePattern.to_number(v), seed, site))
			if p is float or p is int:
				return recv.degrade_by(float(p), seed, site)
			return _kind_error(ctx, recv, name)
		"sometimesBy":
			return _sometimes_apply(recv, argv, ctx, site, -1.0)
		"sometimes":
			return _sometimes_apply(recv, argv, ctx, site, 0.5)
		"often":
			return _sometimes_apply(recv, argv, ctx, site, 0.75)
		"rarely":
			return _sometimes_apply(recv, argv, ctx, site, 0.25)
		"almostNever":
			return _sometimes_apply(recv, argv, ctx, site, 0.1)
		"almostAlways":
			return _sometimes_apply(recv, argv, ctx, site, 0.9)
		"someCyclesBy":
			return _some_cycles_apply(recv, argv, ctx, site, -1.0)
		"someCycles":
			return _some_cycles_apply(recv, argv, ctx, site, 0.5)
		"every":
			return _every(recv, argv[0], argv[1])
		"superimpose":
			var t: Callable = argv[0]
			return CuePattern.stack([recv, t.call(recv)])
		"off":
			return _off(recv, argv[0], argv[1], ctx)
	return _kind_error(ctx, recv, name)

static func _kind_error(ctx: Dictionary, recv: CuePattern, name: String) -> CuePattern:
	_error(ctx, null, "E_KIND", "wrong argument kind for '" + name + "'")
	return recv

static func _sometimes_apply(recv: CuePattern, argv: Array, ctx: Dictionary, site: int, default_p: float) -> CuePattern:
	var p: Variant = default_p
	var t: Variant = argv[0]
	if default_p < 0.0:
		p = argv[0]
		t = argv[1]
	if not (t is Callable):
		return _kind_error(ctx, recv, "sometimesBy")
	var seed := int(ctx["seed"])
	if p is CuePattern:
		var p_pat: CuePattern = p
		return CuePattern.patternify_inner(p_pat, func(v: Variant) -> CuePattern:
			return _sometimes_by(recv, CuePattern.to_number(v), t, seed, site))
	if not (p is float or p is int):
		return _kind_error(ctx, recv, "sometimesBy")
	return _sometimes_by(recv, float(p), t, seed, site)

static func _sometimes_by(recv: CuePattern, p: float, t: Callable, seed: int, site: int) -> CuePattern:
	var kept := recv.degrade_by(p, seed, site, false)
	var changed := t.call(recv.degrade_by(1.0 - p, seed, site, true))
	return CuePattern.stack([kept, changed])

static func _some_cycles_apply(recv: CuePattern, argv: Array, ctx: Dictionary, site: int, default_p: float) -> CuePattern:
	var p: Variant = default_p
	var t: Variant = argv[0]
	if default_p < 0.0:
		p = argv[0]
		t = argv[1]
	if not (t is Callable):
		return _kind_error(ctx, recv, "someCyclesBy")
	var seed := int(ctx["seed"])
	if p is CuePattern:
		var p_pat: CuePattern = p
		return CuePattern.patternify_inner(p_pat, func(v: Variant) -> CuePattern:
			return _some_cycles_by(recv, CuePattern.to_number(v), t, seed, site))
	if not (p is float or p is int):
		return _kind_error(ctx, recv, "someCyclesBy")
	return _some_cycles_by(recv, float(p), t, seed, site)

static func _some_cycles_by(recv: CuePattern, p: float, t: Callable, seed: int, site: int) -> CuePattern:
	var changed := t.call(recv)
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		var span: CueSpan = state["span"]
		for sub: CueSpan in span.span_cycles():
			var c := sub.begin.cycle()
			var pick := changed if CueSignals.hash01(seed, site, CueFrac.make(c)) < p else recv
			out.append_array(pick.query.call(CuePattern.make_state(sub, state["controls"])))
		return out
	var parts: Array[CuePattern] = [recv, changed]
	return CuePattern._keeping(CuePattern.new(q), parts)

static func _every(recv: CuePattern, k: Variant, t: Callable) -> CuePattern:
	if k is CuePattern:
		var k_pat: CuePattern = k
		return CuePattern.patternify_inner(k_pat, func(v: Variant) -> CuePattern:
			return _every_const(recv, floori(CuePattern.to_number(v)), t))
	if k is float or k is int:
		return _every_const(recv, floori(float(k)), t)
	return recv

static func _every_const(recv: CuePattern, n: int, t: Callable) -> CuePattern:
	if n <= 0:
		return recv
	if n == 1:
		return t.call(recv)
	var pats: Array[CuePattern] = [t.call(recv)]
	for i in n - 1:
		pats.append(recv)
	return CuePattern.slowcat_prime(pats)

static func _off(recv: CuePattern, c: Variant, t: Callable, ctx: Dictionary) -> CuePattern:
	if c is CuePattern:
		var c_pat: CuePattern = c
		var shifted := CuePattern.patternify_inner(c_pat, func(v: Variant) -> CuePattern:
			return recv.late(CuePattern.to_frac(v)))
		return CuePattern.stack([recv, t.call(shifted)])
	if c is float or c is int:
		return CuePattern.stack([recv, t.call(recv.late(CueFrac.from_float(float(c))))])
	return _kind_error(ctx, recv, "off")

static func _time(recv: CuePattern, arg: Variant, build: Callable) -> CuePattern:
	if arg is CuePattern:
		var arg_pat: CuePattern = arg
		return CuePattern.patternify_inner(arg_pat, func(v: Variant) -> CuePattern:
			return build.call(recv, CuePattern.to_frac(v)))
	if arg is float or arg is int:
		return build.call(recv, CueFrac.from_float(float(arg)))
	return CuePattern.silence()

static func _euclid_apply(recv: CuePattern, k: Variant, n: Variant, r: Variant) -> CuePattern:
	if k is CuePattern:
		var k_pat: CuePattern = k
		var n_outer := n
		var r_outer := r
		return CuePattern.patternify_inner(k_pat, func(v: Variant) -> CuePattern:
			return _euclid_apply(recv, floori(CuePattern.to_number(v)), n_outer, r_outer))
	if n is CuePattern:
		var n_pat: CuePattern = n
		var k_outer := k
		var r_outer := r
		return CuePattern.patternify_inner(n_pat, func(v: Variant) -> CuePattern:
			return _euclid_apply(recv, k_outer, floori(CuePattern.to_number(v)), r_outer))
	if r is CuePattern:
		var r_pat: CuePattern = r
		var k_outer := k
		var n_outer := n
		return CuePattern.patternify_inner(r_pat, func(v: Variant) -> CuePattern:
			return _euclid_apply(recv, k_outer, n_outer, floori(CuePattern.to_number(v))))
	return recv.euclid(floori(float(k)), floori(float(n)), floori(float(r)))

static func _range_apply(recv: CuePattern, lo: Variant, hi: Variant) -> CuePattern:
	if (lo is float or lo is int) and (hi is float or hi is int):
		return recv.range(float(lo), float(hi))
	return recv.range_pat(_to_pattern(lo), _to_pattern(hi))

static func _to_pattern(v: Variant) -> CuePattern:
	if v is CuePattern:
		return v
	if v is float or v is int:
		return CuePattern.pure(float(v))
	return CuePattern.silence()

static func _apply_control(recv: CuePattern, arg: Variant, key: String) -> CuePattern:
	var arg_pat := _to_pattern(arg)
	return recv.app_left(arg_pat, func(l: Variant, r: Variant) -> Variant:
		var d: Dictionary = {}
		if l is Dictionary:
			d = (l as Dictionary).duplicate()
		if r is Dictionary:
			d.merge(r, true)
		else:
			d[key] = r
		return d)

static func _scale_apply(recv: CuePattern, scale_pat: CuePattern) -> CuePattern:
	# Each scale name is parsed once, not once per event. A pattern holds only
	# the names its source writes, so this stays small.
	var scales: Dictionary = {}
	return recv.app_left(scale_pat, func(l: Variant, sc: Variant) -> Variant:
		if not (sc is String):
			return null
		if not scales.has(sc):
			scales[sc] = CueTheory.parse_scale(sc)
		var parsed: Dictionary = scales[sc]
		if not bool(parsed.get("ok", false)):
			return null
		if not (l is Dictionary):
			return l
		var d: Dictionary = (l as Dictionary).duplicate()
		if not d.has("n"):
			return d
		var midi := CueTheory.degree_to_midi(floori(float(d["n"])), parsed)
		d.erase("n")
		d["note"] = midi
		return d)

## The MIDI note number [param index] of the chord of a colour (CueTheory.CHORD_COLOURS) on
## [param degree] of a parsed scale. 0 is the root and the numbers count up the chord's notes: in a
## triad 1 is the third, 2 the fifth, 3 the root an octave up and -1 the fifth an octave down; a
## chord of four notes has its fourth at 3. Past the last note the chord starts again above it, an
## octave up, or two where it is wider than an octave ("9"), so a higher number is a higher note.
## "voiced" folds the notes into the octave from the key's root up, so 0 is the lowest and not
## always the root.
static func chord_note(degree: int, index: int, scale: Dictionary, voiced: bool, colour: String = "") -> int:
	var notes := CueTheory.chord_tones(degree, colour, scale)
	if voiced:
		var root: int = scale.root_midi
		var folded: Array[int] = []
		for note: int in notes:
			var within := root + posmod(note - root, 12)
			if not folded.has(within):
				folded.append(within)
		folded.sort()
		notes = folded
	var step := posmod(index, notes.size())
	var repeat := (index - step) / notes.size()
	var octaves := (notes[-1] - notes[0]) / 12 + 1
	return notes[step] + 12 * octaves * repeat

# chord() and voiced(). `progression` holds chords of `key`: the argument, or the chords and key of
# the state the line belongs to, whatever plays at the time looked up. It counts as the pattern does,
# which for a state's lines, layers and intro is how its chords count; an outro and a fill start
# later, and have the state's count in controls["count"] (see CueScheduler). A stinger asks the
# player for the chord playing (controls["chord"]).
static func _chord_apply(recv: CuePattern, progression: CuePattern, key: String, from: ChordsOf, voiced: bool) -> CuePattern:
	var own_scale := CueTheory.parse_scale(key)
	# Only a progression given as an argument depends on nothing but time, so only it may be cached.
	var pure := from == ChordsOf.ARGUMENT and progression.time_only
	var inner := recv.query if pure else CuePattern.cached(recv).query
	var q := func(state: Dictionary) -> Array[CueHap]:
		var out: Array[CueHap] = []
		var controls: Dictionary = state["controls"]
		for h: CueHap in inner.call(state):
			if not (h.value is Dictionary and (h.value as Dictionary).has("n")):
				out.append(h)
				continue
			var t: CueFrac = h.part.begin
			if h.whole != null:
				t = h.whole.begin
			var degree := 0
			var colour := ""
			var scale := own_scale
			var source: Variant = h.from
			if from == ChordsOf.PLAYING and controls.has("chord"):
				var found: Array = (controls["chord"] as Callable).call(float(controls["t0"]) + t.to_float())
				if found.is_empty():
					continue
				degree = found[0]
				scale = found[1]
				colour = found[2]
			else:
				if from == ChordsOf.STATE and not (controls.get("count", []) as Array).is_empty():
					t = t.add(CueFrac.from_float(_count_shift(controls, t.to_float())))
				var hits: Array[CueHap] = progression.query.call(CuePattern.make_state(CueSpan.new(t, t), controls))
				if hits.is_empty() or not bool(scale.get("ok", false)):
					continue
				var chord: Array = hits[0].value
				degree = chord[0]
				colour = chord[1]
				if hits[0].from != null:
					source = CueHap.join_from(source, hits[0].from)
			var d: Dictionary = (h.value as Dictionary).duplicate()
			d["note"] = chord_note(degree, floori(float(d["n"])), scale, voiced, colour)
			d.erase("n")
			out.append(CueHap.new(h.whole, h.part, d, source))
		return out
	var pattern := CuePattern.new(q)
	pattern.time_only = pure and recv.time_only
	pattern.sliceable = pure and recv.sliceable
	pattern.grid = recv.grid
	return pattern

# What to add to a time of a source that starts after its state's chords began to count: they count
# from the start of the intro, and again from the start of the body.
static func _count_shift(controls: Dictionary, t: float) -> float:
	var t0 := float(controls["t0"])
	var count: Array = controls["count"]   # [intro_from, origin]
	return t0 - float(count[1] if t0 + t + CueConductor.ON_BEAT >= float(count[1]) else count[0])

static func _transpose_apply(recv: CuePattern, amount: Variant, add_mode: bool) -> CuePattern:
	var amount_pat := _to_pattern(amount)
	return recv.app_left(amount_pat, func(l: Variant, x: Variant) -> Variant:
		var d: Dictionary = {}
		if l is Dictionary:
			d = (l as Dictionary).duplicate()
		var delta := CuePattern.to_number(x)
		if add_mode:
			if d.has("n"):
				d["n"] = float(d["n"]) + delta
			elif d.has("note"):
				d["note"] = float(d["note"]) + delta
		else:
			if d.has("note"):
				d["note"] = float(d["note"]) + delta
			elif d.has("n"):
				d["n"] = float(d["n"]) + delta
		return d)
