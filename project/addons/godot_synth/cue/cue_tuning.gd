class_name CueTuning
extends RefCounted
## The tuning a cue's "tuning" statement names, for the validator, the compiler and the export.

const NAMES: Array[String] = ["just", "pythagorean", "meantone", "werckmeister", "equal"]
## The catalog role whose instruments are never tuned: their notes pick the drum.
const UNTUNED_ROLE := "drums"

## [param node] is the parsed statement, [param key_text] the cue's "key" ("" for none), whose root
## is the tuning's where the statement names none. Returns {"tuning": SynthTuning, "error": ""} or
## {"tuning": null, "error": what is wrong}.
static func build(node: Dictionary, key_text: String) -> Dictionary:
	var path := String(node.get("path", ""))
	if node.has("path"):
		return load_file(path)
	var kind := String(node.get("kind", ""))
	if not kind in NAMES:
		return _fail("unknown tuning '%s': %s or a file in quotes" % [kind, ", ".join(NAMES)])
	var steps := int(node.get("steps", -1))
	if kind == "equal":
		if steps < 1 or steps > 1024:
			return _fail("equal takes the number of steps in an octave, 1 to 1024, as in tuning equal 19")
	elif node.has("steps"):
		return _fail("%s takes no number, only a root, as in tuning %s D" % [kind, kind])
	var root := String(node.get("root", ""))
	if root == "":
		root = _root_of(key_text)
	if not _is_root(root):
		return _fail("'%s' is not a root: a note such as C, F# or Bb" % root)
	var made: SynthTuning = null
	match kind:
		"equal":
			made = SynthTuning.equal(steps, root)
		"just":
			made = SynthTuning.just(root)
		"pythagorean":
			made = SynthTuning.pythagorean(root)
		"meantone":
			made = SynthTuning.meantone(root)
		"werckmeister":
			made = SynthTuning.werckmeister(root)
	return {"tuning": made, "error": ""}

## A SynthTuning resource or Scala .scl text at a res://, uid:// or user:// path.
static func load_file(path: String) -> Dictionary:
	if not (path.begins_with("res://") or path.begins_with("uid://") or path.begins_with("user://")):
		return _fail("a tuning file is a res://, uid:// or user:// path, not '%s'" % path)
	if path.get_extension().to_lower() == "scl":
		if not FileAccess.file_exists(path):
			return _fail("there is no file '%s' (an export needs a filter for .scl files, unless a cue names it)" % path)
		var parsed := SynthTuning.from_scala(FileAccess.get_file_as_string(path))
		if parsed == null:
			return _fail("'%s' is not a Scala tuning (the warning says why)" % path)
		return {"tuning": parsed, "error": ""}
	if not ResourceLoader.exists(path):
		return _fail("there is no file '%s'" % path)
	var loaded := load(path) as SynthTuning
	if loaded == null:
		return _fail("'%s' is not a SynthTuning" % path)
	return {"tuning": loaded, "error": ""}

# "Bb4:majPent" -> "Bb"; "C" with no key.
static func _root_of(key_text: String) -> String:
	var root := key_text.get_slice(":", 0).rstrip("0123456789")
	if root == "":
		return "C"
	return root.left(1).to_upper() + root.substr(1)

# A note name, without an octave.
static func _is_root(root: String) -> bool:
	if root == "" or not root.left(1).to_upper() in ["A", "B", "C", "D", "E", "F", "G"]:
		return false
	for i: int in range(1, root.length()):
		if not root[i] in ["#", "b", "s"]:
			return false
	return true

static func _fail(message: String) -> Dictionary:
	return {"tuning": null, "error": message}
