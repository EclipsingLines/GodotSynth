@tool
extends RefCounted
## The project cue catalog as the Instruments dock edits it: the raw JSON, undo and redo, and the
## file. No UI.
##
## What the panel does not know (unknown keys, the order of instruments and keys) is kept. A file
## that cannot be read is never written.

const JsonScript = preload("rack_json.gd")

const DEFAULT_PROJECT_PATH := "res://cue_instruments.json"
const UNDO_LIMIT := 100
const NOT_UTF8 := "not UTF-8 text"
## Values a key has when the entry does not name it. Such a value is not added to an entry.
const DEFAULTS := {"role": "", "tags": [], "description": "", "polyphony": 4, "default_note": 60,
		"trim_db": 0, "silent": false}

## The catalog file, or "" when the project has none.
var path: String = ""
## Why the file cannot be edited, or "".
var problem: String = ""
## The file was changed outside while there were unsaved edits.
var conflict: bool = false

var _data: Dictionary = {"version": 1, "instruments": {}}
var _json := JsonScript.new()
var _disk_text: String = ""
var _saved_state: String = var_to_str(_data)
var _undo: Array[Dictionary] = []
var _redo: Array[Dictionary] = []
var _merge: String = ""
var _bom: bool = false


## Reads [param p_path] and forgets all edits and the undo history.
func open(p_path: String) -> void:
	path = p_path
	problem = ""
	conflict = false
	_undo.clear()
	_redo.clear()
	_merge = ""
	_data = {"version": 1, "instruments": {}}
	_json = JsonScript.new()
	_disk_text = ""
	_bom = false
	if not path.is_empty():
		if not FileAccess.file_exists(path):
			problem = "the file does not exist"
		else:
			var file := _read(path)
			_disk_text = file["text"]
			_bom = file["bom"]
			# Godot puts U+FFFD where it cannot read a byte, and a save would keep that.
			var parsed: Variant = _json.parse(_disk_text) if file["utf8"] else null
			if not file["utf8"]:
				problem = NOT_UTF8
			elif parsed == null:
				problem = _json.error
			elif not (parsed.get("version") is int or parsed.get("version") is float) or int(parsed["version"]) != 1:
				problem = "version must be 1"
			elif not parsed.get("instruments") is Dictionary:
				problem = "instruments missing"
			else:
				_data = parsed
	_saved_state = var_to_str(_data)


## Writes an empty catalog to [param p_path] unless a file is there, and opens it.
func create(p_path: String) -> String:
	if not FileAccess.file_exists(p_path):
		var error := _write_file(p_path, "{\n  \"version\": 1,\n  \"instruments\": {}\n}\n")
		if not error.is_empty():
			return error
	open(p_path)
	return ""


func is_editable() -> bool:
	return not path.is_empty() and problem.is_empty()


func is_dirty() -> bool:
	return var_to_str(_data) != _saved_state


## The file's contents as [method save] would write them.
func text() -> String:
	return _json.write(_data)


## "" on success. Nothing is written over a change made outside, or to a file that cannot be read.
func save() -> String:
	if not is_editable():
		return "%s: %s" % [path, problem if not problem.is_empty() else "no catalog"]
	if FileAccess.file_exists(path):
		var now := _read(path)
		if now["text"] != _disk_text:
			check_disk()
		# Also after "keep my edits": such a file is never written.
		if not now["utf8"]:
			return "%s: %s" % [path, NOT_UTF8]
	# Also without a new change: edits restored from a session before wait for the same answer.
	if conflict:
		return path + " was changed outside: reload it, or keep your edits, first"
	var out := text()
	var error := _write_file(path, out, _bom)
	if error.is_empty():
		_disk_text = out
		_saved_state = var_to_str(_data)
		_merge = ""
		conflict = false
	return error


## Whether the file is not what was last read or written.
func changed_outside() -> bool:
	if path.is_empty():
		return false
	if not FileAccess.file_exists(path):
		return problem != "the file does not exist"
	return _read(path)["text"] != _disk_text


## Looks for a change made by someone else. Without unsaved edits the file is read again.
## Returns "same", "reloaded" or "conflict".
func check_disk() -> String:
	if path.is_empty():
		return "same"
	var exists := FileAccess.file_exists(path)
	var now: String = _read(path)["text"] if exists else ""
	if now == _disk_text and (exists or problem == "the file does not exist" or is_dirty()):
		return "conflict" if conflict else "same"
	if is_dirty():
		# A deleted file is simply written again by the next save.
		conflict = exists
		return "conflict" if conflict else "same"
	open(path)
	return "reloaded"


## After a conflict: the edits stay, and the next save writes over the outside change.
func keep_mine() -> void:
	_disk_text = _read(path)["text"]
	conflict = false


## For keeping unsaved edits while the plugin is off.
func pending() -> Dictionary:
	return {"path": path, "disk": _disk_text, "text": text()} if is_dirty() else {}


func restore_pending(stored: Dictionary) -> bool:
	if not is_editable() or str(stored.get("path", "")) != path:
		return false
	var parsed: Variant = JsonScript.new().parse(str(stored.get("text", "")))
	if parsed == null or not parsed.get("instruments") is Dictionary:
		return false
	_checkpoint("")
	_data = parsed
	conflict = str(stored.get("disk", "")) != _disk_text
	return true


func names() -> PackedStringArray:
	return PackedStringArray((_data["instruments"] as Dictionary).keys())


func has(name: String) -> bool:
	return (_data["instruments"] as Dictionary).has(name)


## A copy of the entry, {} when there is none or it is not an object.
func entry(name: String) -> Dictionary:
	var found: Variant = (_data["instruments"] as Dictionary).get(name)
	return (found as Dictionary).duplicate(true) if found is Dictionary else {}


static func is_valid_name(name: String) -> bool:
	return RegEx.create_from_string(CueCatalog.NAME_PATTERN).search(name) != null


## [param wanted] as a name a cue can write, and one that no instrument of the catalog has.
func unique_name(wanted: String) -> String:
	var clean := RegEx.create_from_string("[^a-zA-Z0-9_]+").sub(wanted.strip_edges(), "_", true)
	clean = RegEx.create_from_string("^[^a-zA-Z]+").sub(clean, "").rstrip("_")
	if clean.is_empty():
		clean = "instrument"
	var name := clean
	var number := 2
	while has(name):
		name = "%s%d" % [clean, number]
		number += 1
	return name


## The path as the catalog stores it: "uid://" when the resource has one.
static func stored_path(resource_path: String) -> String:
	if resource_path.begins_with("uid://"):
		return resource_path
	var id := ResourceLoader.get_resource_uid(resource_path)
	return ResourceUID.id_to_text(id) if id != ResourceUID.INVALID_ID else resource_path


## The path as a person reads it.
static func shown_path(stored: String) -> String:
	if not stored.begins_with("uid://"):
		return stored
	var id := ResourceUID.text_to_id(stored)
	return ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else stored + " (not found)"


## Adds a whole entry under [param name], made valid and unique. Returns the name used, or "".
func add(wanted: String, new_entry: Dictionary) -> String:
	if not is_editable():
		return ""
	var name := unique_name(wanted)
	_checkpoint("")
	_data["instruments"][name] = new_entry.duplicate(true)
	return name


func duplicate(name: String) -> String:
	return add(name, entry(name)) if has(name) else ""


## False for a name a cue cannot write or one that is taken. The order stays.
func rename(name: String, to: String) -> bool:
	if not is_editable() or not has(name) or has(to) or not is_valid_name(to):
		return false
	_checkpoint("")
	var renamed: Dictionary = {}
	for key: String in _data["instruments"]:
		renamed[to if key == name else key] = _data["instruments"][key]
	_data["instruments"] = renamed
	return true


func remove(name: String) -> void:
	if is_editable() and has(name):
		_checkpoint("")
		(_data["instruments"] as Dictionary).erase(name)


## Sets a key of an entry. Edits of the same key in a row are one undo step.
func set_field(name: String, key: String, value: Variant) -> void:
	if not is_editable() or not _data["instruments"].get(name) is Dictionary:
		return
	var target: Dictionary = _data["instruments"][name]
	value = _tidy(value)
	if target.has(key):
		if typeof(target[key]) == TYPE_FLOAT and value is int:
			value = float(value)
		if var_to_str(target[key]) == var_to_str(value):
			return
	elif DEFAULTS.has(key) and var_to_str(_tidy(DEFAULTS[key])) == var_to_str(value):
		return
	_checkpoint("field|%s|%s" % [name, key])
	target[key] = value


## Adds or replaces a control. Keys of the old control that the new one does not name are kept.
func set_control(name: String, control: String, spec: Dictionary) -> void:
	if not is_editable() or not _data["instruments"].get(name) is Dictionary:
		return
	var target: Dictionary = _data["instruments"][name]
	var controls: Dictionary = target["controls"] if target.get("controls") is Dictionary else {}
	var old: Dictionary = controls[control] if controls.get(control) is Dictionary else {}
	var merged := old.duplicate(true)
	# An out_lo or out_hi that was left out follows lo or hi: pin it before they move.
	for pair: Array in [["lo", "out_lo"], ["hi", "out_hi"]]:
		if spec.has(pair[0]) and old.has(pair[0]) and not old.has(pair[1]) and not spec.has(pair[1]) \
				and (old[pair[0]] is int or old[pair[0]] is float) and old[pair[0]] != spec[pair[0]]:
			merged[pair[1]] = old[pair[0]]
	for key: String in spec:
		var value: Variant = _tidy(spec[key])
		if old.has(key) and typeof(old[key]) == TYPE_FLOAT and value is int:
			value = float(value)
		# Left out, out_lo and out_hi are lo and hi, and curve is linear.
		var implied: Variant = {"out_lo": merged.get("lo"), "out_hi": merged.get("hi"), "curve": "linear"}.get(key)
		if not old.is_empty() and not old.has(key) and implied != null and implied == value:
			continue
		merged[key] = value
	if controls.has(control) and var_to_str(merged) == var_to_str(controls[control]):
		return
	_checkpoint("control|%s|%s" % [name, control])
	controls[control] = merged
	target["controls"] = controls


func remove_control(name: String, control: String) -> void:
	if not is_editable() or not entry(name).get("controls") is Dictionary or not entry(name)["controls"].has(control):
		return
	_checkpoint("")
	(_data["instruments"][name]["controls"] as Dictionary).erase(control)


func rename_control(name: String, control: String, to: String) -> bool:
	var controls: Variant = entry(name).get("controls")
	if not is_editable() or not controls is Dictionary or not controls.has(control) or controls.has(to) \
			or not is_valid_name(to):
		return false
	_checkpoint("")
	var renamed: Dictionary = {}
	for key: String in _data["instruments"][name]["controls"]:
		renamed[to if key == control else key] = _data["instruments"][name]["controls"][key]
	_data["instruments"][name]["controls"] = renamed
	return true


func can_undo() -> bool:
	return not _undo.is_empty()


func can_redo() -> bool:
	return not _redo.is_empty()


func undo() -> void:
	if can_undo():
		_redo.append(_data)
		_data = _undo.pop_back()
		_merge = ""


func redo() -> void:
	if can_redo():
		_undo.append(_data)
		_data = _redo.pop_back()
		_merge = ""


func _checkpoint(merge: String) -> void:
	if merge.is_empty() or merge != _merge or not _redo.is_empty():
		_undo.append(_data.duplicate(true))
		if _undo.size() > UNDO_LIMIT:
			_undo.pop_front()
	_redo.clear()
	_merge = merge


# A whole number is written without ".0".
static func _tidy(value: Variant) -> Variant:
	if value is float and is_finite(value) and value == roundf(value):
		return int(value)
	if value is PackedStringArray:
		return Array(value)
	return value


# {text, bom, utf8}: the text without a byte order mark, and whether it holds every byte.
static func _read(from: String) -> Dictionary:
	var bytes := FileAccess.get_file_as_bytes(from)
	var bom := bytes.size() >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
	if bom:
		bytes = bytes.slice(3)
	var decoded := bytes.get_string_from_utf8()
	return {"text": decoded, "bom": bom, "utf8": decoded.to_utf8_buffer() == bytes}


static func _write_file(to: String, out: String, bom: bool = false) -> String:
	var file := FileAccess.open(to, FileAccess.WRITE)
	if file == null:
		return "%s cannot be written: %s" % [to, error_string(FileAccess.get_open_error())]
	if bom:
		file.store_buffer(PackedByteArray([0xEF, 0xBB, 0xBF]))
	file.store_string(out)
	file.close()
	return ""
