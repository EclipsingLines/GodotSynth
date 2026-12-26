## Generates the function and instrument tables in docs/cue-language.md.
##
## The page is hand-written except for three marker-delimited blocks: the keyword
## table comes from KEYWORDS, the function table from CueLib.FUNCTIONS and the
## instrument table from CueCatalog. The Cue dock reads the same tables.
## tools/cue_reference.gd is the CLI wrapper; --check only reports whether the
## page is up to date.
class_name CueReference
extends RefCounted

const FUNCTIONS_BEGIN: String = "<!-- BEGIN GENERATED: functions -->"
const FUNCTIONS_END: String = "<!-- END GENERATED: functions -->"
const INSTRUMENTS_BEGIN: String = "<!-- BEGIN GENERATED: instruments -->"
const INSTRUMENTS_END: String = "<!-- END GENERATED: instruments -->"
const KEYWORDS_BEGIN: String = "<!-- BEGIN GENERATED: keywords -->"
const KEYWORDS_END: String = "<!-- END GENERATED: keywords -->"

## What each keyword of CueValidator means. "statement": it starts a line.
const KEYWORDS: Dictionary = {
	"tempo": {"statement": true, "form": "tempo bpm [beats/unit]",
		"help": "Beats per minute and meter. One cycle is one bar. A state's header may give the state its own (tempo bpm), a transition may glide to it (tempo cycles), and bind tempo lets a param drive it.",
		"example": "tempo 90 3/4"},
	"seed": {"statement": true, "form": "seed number",
		"help": "Seed of every random function.",
		"example": "seed 42"},
	"let": {"statement": true, "form": "let name = expr",
		"help": "Names a pattern or a transform, to use further down.",
		"example": "let drums = s(\"kick ~ snare ~\")"},
	"param": {"statement": true, "form": "param name [lo..hi] = default",
		"help": "A number the game can set. The range is 0..1 when left out.",
		"example": "param danger 0..1 = 0"},
	"state": {"statement": true, "form": "state name [hold bars] [tempo bpm]:",
		"help": "A state of the music. Its lines follow, indented two spaces, with layers, an intro and an outro among them.",
		"example": "state calm:"},
	"transition": {"statement": true, "form": "transition from -> to [on quant] [fade cycles] [tempo cycles] [sync] [skip outro] [stop bars | stutter bars [into n]] [fill expr]",
		"help": "How to switch between states. from may be * for any state.",
		"example": "transition calm -> fight on bar fade 1"},
	"stinger": {"statement": true, "form": "stinger name [on quant] [len cycles]: expr",
		"help": "A short phrase the game can play over the music.",
		"example": "stinger found on beat: s(\"snare*4\")"},
	"bind": {"statement": true, "form": "bind instrument.control <- param [lo..hi]  |  bind tempo <- param lo..hi",
		"help": "Makes a param move an instrument's control, or the tempo (between two numbers of BPM, read on each beat).",
		"example": "bind pad.lpf <- danger 400..4000"},
	"on": {"statement": false, "form": "on quant",
		"help": "When a transition or stinger happens: now, beat, bar, N beats or N bars.",
		"example": "transition calm -> fight on 4 bars"},
	"fade": {"statement": false, "form": "fade cycles",
		"help": "Crossfades a transition over this many cycles.",
		"example": "transition calm -> fight fade 2"},
	"fill": {"statement": false, "form": "fill expr",
		"help": "A pattern played along with the switch.",
		"example": "transition calm -> fight fill s(\"snare*8\")"},
	"len": {"statement": false, "form": "len cycles",
		"help": "How long a stinger plays (default 1).",
		"example": "stinger win len 2: s(\"kick*8\")"},
	"now": {"statement": false, "form": "on now",
		"help": "Right away.",
		"example": "transition * -> calm on now"},
	"beat": {"statement": false, "form": "on beat",
		"help": "At the next beat.",
		"example": "stinger hit on beat: s(\"snare\")"},
	"bar": {"statement": false, "form": "on bar",
		"help": "At the next bar line.",
		"example": "transition calm -> fight on bar"},
	"bars": {"statement": false, "form": "on N bars",
		"help": "At the next bar whose number is a multiple of N.",
		"example": "transition * -> calm on 4 bars"},
	"beats": {"statement": false, "form": "on N beats",
		"help": "At the next beat that is a multiple of N.",
		"example": "transition * -> calm on 2 beats"},
}

## Words that are keywords only where the language reads them, and no reserved names: a let may be
## called the same. "statement": it starts a line, at the top of the file or under a state's header.
const SETTINGS: Dictionary = {
	"tuning": {"statement": true, "form": "tuning name [steps] [root] \\| \"path\"",
		"help": "The tuning of the cue's instruments, those of the role drums apart: just, pythagorean, meantone, werckmeister or equal N from a root (else the key's, else C), or a SynthTuning or Scala .scl file.",
		"example": "tuning just C"},
	"key": {"statement": true, "form": "key root:mode",
		"help": "The key of the cue, or under a state's header of that state: what scale() without an argument and the game's sound effects use.",
		"example": "key D:minor"},
	"chords": {"statement": true, "form": "chords \"degrees\"",
		"help": "The chords that chord() and the game's sound effects follow, as degrees of the key, each with an optional colour as in 4:dom7, at the top of the file or under a state's header.",
		"example": "chords \"<0 5:maj7 3:sus2 4:dom7>\""},
	"when": {"statement": true, "form": "when param > number [for bars]: from -> to",
		"help": "Switches state by itself when a param passes a limit (> or <). from may be * for any state. The first rule that applies wins.",
		"example": "when danger > 0.6 for 1: calm -> fight"},
	"after": {"statement": true, "form": "after bars: from -> to [@weight] [\\| to [@weight]]...",
		"help": "Leaves a state by itself once it has played that many bars. Between alternatives the cue's seed picks, a heavier one more often.",
		"example": "after 8: verse -> chorus | bridge@0.5"},
	"for": {"statement": false, "form": "for bars",
		"help": "How long the condition of a rule must have held. Left out: not at all.",
		"example": "when danger < 0.3 for 4: fight -> calm"},
	"hold": {"statement": false, "form": "state name hold bars:",
		"help": "How long the state stays at least, from where it is entered, before a rule can leave it. set_state() is not held back.",
		"example": "state fight hold 4:"},
	"duck": {"statement": true, "form": "duck target by trigger [to gain] [over bars]",
		"help": "Dips the target instrument on every hit of the trigger and lets it swell back. target may be * for all but the trigger. A silent marker can be the trigger.",
		"example": "duck pad by kick to 0.4 over 0.25"},
	"by": {"statement": false, "form": "duck target by trigger",
		"help": "Names the instrument whose hits duck the target.",
		"example": "duck bass by kick"},
	"to": {"statement": false, "form": "to gain",
		"help": "The gain at the bottom of a duck, 0 to 1 (default 0.4).",
		"example": "duck pad by kick to 0.2"},
	"over": {"statement": false, "form": "over bars",
		"help": "How many bars a duck takes from the bottom back to full, above 0 and at most 16 (default 0.25).",
		"example": "duck pad by kick over 0.5"},
}

## Absolute path of docs/cue-language.md.
static func default_doc_path() -> String:
	return ProjectSettings.globalize_path("res://").path_join("../docs/cue-language.md")

## Signature text of one FUNCTIONS entry.
static func signature(name: String, entry: Dictionary) -> String:
	var max_args := int(entry.get("max_args", 0))
	if max_args == 0:
		if String(entry.get("kind", "")) == "method":
			return name + "()"
		return name
	var kinds: Array = entry.get("arg_kinds", [])
	if max_args == -1:
		var last := ""
		if not kinds.is_empty():
			last = String(kinds[kinds.size() - 1])
		return name + "(" + last + "...)"
	var min_args := int(entry.get("min_args", 0))
	var parts := PackedStringArray()
	for i: int in range(max_args):
		var kind := ""
		if i < kinds.size():
			kind = String(kinds[i])
		elif not kinds.is_empty():
			kind = String(kinds[kinds.size() - 1])
		if i < min_args:
			parts.append(kind)
		else:
			parts.append("[" + kind + "]")
	return name + "(" + ", ".join(parts) + ")"

## The functions table: a markdown table, header then one row per function sorted by name.
static func functions_block() -> String:
	var lines := PackedStringArray()
	lines.append("| Name | Kind | Signature | What it does |")
	lines.append("|---|---|---|---|")
	var names: Array = CueLib.FUNCTIONS.keys()
	names.sort()
	for name: String in names:
		var entry: Dictionary = CueLib.FUNCTIONS[name]
		var kind := String(entry.get("kind", ""))
		if bool(entry.get("also_method", false)):
			kind += ", method"
		lines.append("| `" + name + "` | " + kind + " | `" + signature(name, entry) + "` | "
				+ String(entry.get("help", "")) + " |")
	return "\n".join(lines)

## The keywords table, in the order of KEYWORDS.
static func keywords_block() -> String:
	var lines := PackedStringArray()
	lines.append("| Keyword | Form | What it does |")
	lines.append("|---|---|---|")
	for name: String in KEYWORDS.keys() + SETTINGS.keys():
		var entry: Dictionary = KEYWORDS.get(name, SETTINGS.get(name))
		lines.append("| `%s` | `%s` | %s |" % [name, entry["form"], entry["help"]])
	return "\n".join(lines)

## The instruments block: the catalog's prompt table in a text fence.
static func instruments_block(catalog: CueCatalog) -> String:
	return "```text\n" + catalog.to_prompt_table().rstrip("\n") + "\n```"

## Replaces what lies between the two marker lines.
## Returns {ok: bool, text: String, error: String}; on an error text is doc unchanged.
static func replace_block(doc: String, begin: String, end: String, body: String) -> Dictionary:
	var begin_count := doc.count(begin)
	var end_count := doc.count(end)
	if begin_count == 0:
		return _failure(doc, "begin marker not found: " + begin)
	if end_count == 0:
		return _failure(doc, "end marker not found: " + end)
	if begin_count > 1:
		return _failure(doc, "begin marker appears more than once: " + begin)
	if end_count > 1:
		return _failure(doc, "end marker appears more than once: " + end)
	var begin_at := doc.find(begin)
	var end_at := doc.find(end)
	if end_at < begin_at:
		return _failure(doc, "end marker comes before begin marker: " + end)
	var prefix := doc.substr(0, begin_at + begin.length())
	var suffix := doc.substr(end_at)
	return {"ok": true, "text": prefix + "\n" + body + "\n" + suffix, "error": ""}

## Applies the blocks: keywords, functions, instruments.
## Returns {ok: bool, text: String, error: String}; on an error text is doc unchanged.
static func regenerate(doc: String, catalog: CueCatalog) -> Dictionary:
	var keywords := replace_block(doc, KEYWORDS_BEGIN, KEYWORDS_END, keywords_block())
	if not bool(keywords["ok"]):
		return keywords
	var functions := replace_block(
		String(keywords["text"]), FUNCTIONS_BEGIN, FUNCTIONS_END, functions_block())
	if not bool(functions["ok"]):
		return _failure(doc, String(functions["error"]))
	var instruments := replace_block(
		String(functions["text"]), INSTRUMENTS_BEGIN, INSTRUMENTS_END, instruments_block(catalog))
	if not bool(instruments["ok"]):
		return _failure(doc, String(instruments["error"]))
	return instruments

## CLI logic; args are the user args after "--": [--check] [--doc <path>].
## Returns {lines: Array[String], exit_code: int, error: String}.
static func run(args: PackedStringArray) -> Dictionary:
	var check := false
	var doc_path := ""
	var has_doc := false
	var i := 0
	while i < args.size():
		var arg := String(args[i])
		if arg == "--check":
			check = true
			i += 1
		elif arg == "--doc":
			if i + 1 >= args.size():
				return _usage("--doc needs a path argument")
			doc_path = String(args[i + 1])
			has_doc = true
			i += 2
		else:
			return _usage("unknown argument: " + arg)
	if not has_doc:
		doc_path = default_doc_path()

	var handle := FileAccess.open(doc_path, FileAccess.READ)
	if handle == null:
		return _run_error("cannot read doc: " + doc_path)
	var doc := handle.get_as_text()
	handle.close()

	var catalog := CueCatalog.load_default()
	var result := regenerate(doc, catalog)
	if not bool(result["ok"]):
		return _run_error(String(result["error"]))
	var text := String(result["text"])

	if check:
		if text == doc:
			return {"lines": ["up to date"], "exit_code": 0, "error": ""}
		return {
			"lines": ["out of date: run tools/cue_reference.gd without --check"],
			"exit_code": 1,
			"error": "",
		}
	if text == doc:
		return {"lines": ["unchanged " + doc_path], "exit_code": 0, "error": ""}

	var out := FileAccess.open(doc_path, FileAccess.WRITE)
	if out == null:
		return _run_error("cannot write doc: " + doc_path)
	out.store_string(text)
	out.close()
	return {"lines": ["updated " + doc_path], "exit_code": 0, "error": ""}

static func _failure(doc: String, message: String) -> Dictionary:
	return {"ok": false, "text": doc, "error": message}

static func _usage(message: String) -> Dictionary:
	return {"lines": [], "exit_code": 2, "error": message}

static func _run_error(message: String) -> Dictionary:
	return {"lines": [], "exit_code": 2, "error": message}
