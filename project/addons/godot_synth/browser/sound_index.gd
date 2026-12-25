@tool
extends RefCounted
## Which files of a project are sounds, what is known about each, and search over them.
## No editor classes, so that it can be tested in a headless run.
##
## [method sync] takes the files the project has and keeps those that are sounds by
## their type, without reading them. [method read_pending] reads them a few at a time.

enum Kind { SOUND, RECIPE }
enum State { PENDING, OK, BROKEN }
enum Scope { ALL, BUILTIN, MINE }

## Sounds in here come with the addon.
const BUILTIN_DIR := "res://addons/godot_synth/"
const RECIPE_CLASS := "SynthSfxRecipe"


class Entry:
	extends RefCounted
	var path: String
	var kind: Kind
	var state := State.PENDING
	var modified := 0
	var name: String
	var tags := PackedStringArray()
	var note := 60

	func is_builtin() -> bool:
		return path.begins_with(BUILTIN_DIR)

	## The folder, from the addon's root for a built-in sound.
	func folder() -> String:
		var dir := path.get_base_dir()
		if is_builtin():
			return dir.trim_prefix(BUILTIN_DIR)
		return dir if dir == "res://" else dir.trim_prefix("res://")


## Reads a file for its tags and note. Replaceable, so that a test can count the reads.
var loader: Callable = _read_file
## path -> Entry
var entries := {}
var _pending: Array[String] = []
# path -> [modified, script class] of the plain resources looked at so far.
var _script_classes := {}


## The kind of sound a file of this type holds, or -1 for anything else. [param type] is
## the engine class and [param script_class] the global name of the resource's script. [param bases] is script class -> the class it extends.
static func kind_of(type: String, script_class: String, bases: Dictionary = {}) -> int:
	var seen := {}
	var name := script_class
	while not name.is_empty() and not seen.has(name):
		if name == RECIPE_CLASS:
			return Kind.RECIPE
		seen[name] = true
		name = bases.get(name, "")
	if ClassDB.class_exists(type) and ClassDB.is_parent_class(type, "SynthConfiguration"):
		return Kind.SOUND
	return -1


## Script class -> base class, for [method kind_of].
static func script_bases() -> Dictionary:
	var out := {}
	for info: Dictionary in ProjectSettings.get_global_class_list():
		out[String(info["class"])] = String(info["base"])
	return out


## The files of an EditorFileSystemDirectory tree as [method sync] wants them.
static func list_directory(directory: Object, out: Array[Dictionary] = []) -> Array[Dictionary]:
	if directory == null:
		return out
	for i: int in directory.get_file_count():
		out.append({
			"path": String(directory.get_file_path(i)),
			"type": String(directory.get_file_type(i)),
		})
	for i: int in directory.get_subdir_count():
		list_directory(directory.get_subdir(i), out)
	return out


## Takes over the project's files: [{path, type}], and optionally "modified". New and changed sounds wait to be read, gone ones are dropped.
## Returns whether anything differs.
func sync(files: Array[Dictionary]) -> bool:
	var bases := script_bases()
	var changed := false
	var found := {}
	for file: Dictionary in files:
		var path: String = file["path"]
		if not path.get_extension().to_lower() in ["tres", "res"]:
			continue
		var type: String = file["type"]
		# Most files are of an engine class that is no sound: nothing to ask the disk.
		if type != "Resource" and kind_of(type, "") < 0:
			continue
		var modified: int = file["modified"] if file.has("modified") else FileAccess.get_modified_time(path)
		var kind := kind_of(type, _script_class(path, modified) if type == "Resource" else "", bases)
		if kind < 0:
			continue
		found[path] = true
		var entry: Entry = entries.get(path)
		if entry != null and entry.kind == kind and entry.modified == modified:
			continue
		if entry == null or entry.kind != kind:
			entry = Entry.new()
			entry.path = path
			entry.kind = kind as Kind
			entry.name = path.get_file().get_basename()
			entries[path] = entry
		entry.modified = modified
		_queue(entry)
		changed = true
	for path: String in entries.keys():
		if not found.has(path):
			entries.erase(path)
			_pending.erase(path)
			changed = true
	return changed


## Reads a sound again, for a change that keeps the file's time.
func invalidate(path: String) -> void:
	if entries.has(path):
		_queue(entries[path])


func has_pending() -> bool:
	return not _pending.is_empty()


## Reads waiting files until [param budget_usec] is used up, at least one.
## [param on_read] is called with the Entry and the resource of each good one.
func read_pending(budget_usec: int, on_read: Callable = Callable()) -> int:
	var start := Time.get_ticks_usec()
	var count := 0
	while not _pending.is_empty():
		var entry: Entry = entries[_pending.pop_front()]
		var resource: Resource = loader.call(entry.path)
		count += 1
		_take(entry, resource)
		if entry.state == State.BROKEN:
			push_warning("Sounds: could not read " + entry.path)
		elif on_read.is_valid():
			on_read.call(entry, resource)
		if Time.get_ticks_usec() - start >= budget_usec:
			break
	return count


## The entries that match: every word of [param query] in the name, a tag or the path,
## and every one of [param tags]. Your own sounds come first.
func search(query: String = "", tags: PackedStringArray = [], scope: Scope = Scope.ALL) -> Array[Entry]:
	var words := query.to_lower().split(" ", false)
	var out: Array[Entry] = []
	for entry: Entry in entries.values():
		if scope == Scope.BUILTIN and not entry.is_builtin() or scope == Scope.MINE and entry.is_builtin():
			continue
		var text := "\n".join(PackedStringArray([entry.name, " ".join(entry.tags), entry.path])).to_lower()
		if not Array(words).all(func(word: String) -> bool: return text.contains(word)):
			continue
		if not Array(tags).all(func(tag: String) -> bool: return tag in entry.tags):
			continue
		out.append(entry)
	out.sort_custom(_before)
	return out


## Every tag some sound has, sorted.
func all_tags() -> PackedStringArray:
	var found := {}
	for entry: Entry in entries.values():
		for tag: String in entry.tags:
			found[tag] = true
	var out := PackedStringArray(found.keys())
	out.sort()
	return out


## A path for a copy of [param source] that no file has: in res://sounds (or res://) as
## "my_name" for an addon's sound, beside it as "name_copy" for one of your own.
static func copy_path(source: String, file_exists: Callable = FileAccess.file_exists,
		dir_exists: Callable = DirAccess.dir_exists_absolute) -> String:
	var folder := source.get_base_dir()
	var stem := source.get_file().get_basename()
	if source.begins_with("res://addons/"):
		folder = "res://sounds" if dir_exists.call("res://sounds") else "res://"
		stem = "my_" + stem
	else:
		var suffix := RegEx.create_from_string("_copy(_\\d+)?$")
		stem = suffix.sub(stem, "") + "_copy"
	var path := folder.path_join(stem + ".tres")
	var number := 2
	while file_exists.call(path):
		path = folder.path_join("%s_%d.tres" % [stem, number])
		number += 1
	return path


## Saves a copy of [param source] at [param destination] that shares no sub-resource
## with it and keeps the metadata. Returns "", or why nothing was written.
static func save_copy(source: String, destination: String) -> String:
	if not destination.begins_with("res://") or destination.simplify_path() != destination:
		return "Save it inside the project (res://)."
	if destination.begins_with("res://addons/"):
		return "Save it outside addons/: an addon update overwrites what is in there."
	if not destination.get_extension().to_lower() in ["tres", "res"]:
		return "The name has to end in .tres or .res."
	if FileAccess.file_exists(destination):
		return "%s exists already. Choose another name." % destination
	var original: Resource = load(source)
	if original == null:
		return "%s cannot be read." % source
	var copy := original.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	if not copy.resource_name.is_empty():
		copy.resource_name = destination.get_file().get_basename()
	var error := DirAccess.make_dir_recursive_absolute(destination.get_base_dir())
	if error == OK:
		error = ResourceSaver.save(copy, destination)
	return "" if error == OK else "Could not save %s: %s." % [destination, error_string(error)]


# The editor does not say which script a saved resource has, so the file is asked: the
# first line of a text resource names it, a binary one lists the script it needs.
func _script_class(path: String, modified: int) -> String:
	var known: Array = _script_classes.get(path, [])
	if not known.is_empty() and known[0] == modified:
		return known[1]
	var name := ""
	if path.get_extension().to_lower() == "tres":
		var file := FileAccess.open(path, FileAccess.READ)
		var head := file.get_line() if file != null else ""
		var at := head.find("script_class=\"")
		if at >= 0:
			name = head.substr(at + 14).get_slice("\"", 0)
	else:
		for dependency: String in ResourceLoader.get_dependencies(path):
			var script := dependency.get_slice("::", dependency.get_slice_count("::") - 1)
			for info: Dictionary in ProjectSettings.get_global_class_list():
				if info["path"] == script and kind_of("", info["class"], script_bases()) == Kind.RECIPE:
					name = info["class"]
	_script_classes[path] = [modified, name]
	return name


func _queue(entry: Entry) -> void:
	entry.state = State.PENDING
	if not _pending.has(entry.path):
		_pending.append(entry.path)


func _take(entry: Entry, resource: Resource) -> void:
	entry.tags = PackedStringArray()
	entry.note = 60
	var recipe := resource as SynthSfxRecipe
	var good := recipe != null if entry.kind == Kind.RECIPE else resource is SynthConfiguration
	entry.state = State.OK if good else State.BROKEN
	if not good:
		return
	var tags: Variant = resource.get_meta("synth_tags") if resource.has_meta("synth_tags") else null
	if tags is PackedStringArray or tags is Array:
		for tag: Variant in tags:
			if (tag is String or tag is StringName) and not String(tag).is_empty():
				entry.tags.append(String(tag))
	if recipe != null:
		entry.note = roundi(recipe.note)
	else:
		var note: Variant = resource.get_meta("synth_note", 60)
		if resource is SynthDrumKitConfiguration:
			note = preload("res://addons/godot_synth/thumbnails/sound_thumbnail.gd").note_of(resource)
		if note is int or note is float:
			entry.note = clampi(int(note), 0, 127)


# Apart from the editor's copy, which is left alone, and with the engine's own errors
# off: one warning says which file is broken.
static func _read_file(path: String) -> Resource:
	var printing := Engine.print_error_messages
	Engine.print_error_messages = false
	var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	Engine.print_error_messages = printing
	return resource


static func _before(a: Entry, b: Entry) -> bool:
	if a.is_builtin() != b.is_builtin():
		return b.is_builtin()
	var order := a.folder().naturalnocasecmp_to(b.folder())
	if order == 0:
		order = a.name.naturalnocasecmp_to(b.name)
	return order < 0 if order != 0 else a.path < b.path
