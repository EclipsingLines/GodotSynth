@tool
extends RefCounted
# The files of a SynthBake: what may be overwritten, writing them so that a failure leaves
# the old ones, and telling the editor.
#
# What was written is listed in <base>.baked.cfg and not in the SynthBake resource: saving
# that from a script (bake_all.gd) would drop the uid fields from its file.

const _LIST := ".baked.cfg"
# New and replaced files wait under these names until all are in place.
const _NEW := ".baking"
const _OLD := ".replaced"
# Settings of a randomizer that a user may have changed, kept over a new bake.
const _KEPT: Array[String] = ["playback_mode", "random_pitch", "random_volume"]


# {hash, seconds, files, old, owner, owner_uid}, or empty if there is no usable list.
static func record(base: String) -> Dictionary:
	var config := ConfigFile.new()
	if base.is_empty() or not FileAccess.file_exists(base + _LIST) or config.load(base + _LIST) != OK:
		return {}
	var out := {
		"hash": str(config.get_value("bake", "hash", "")),
		"owner": str(config.get_value("bake", "owner", "")),
		"owner_uid": str(config.get_value("bake", "owner_uid", "")),
		"seconds": 0.0,
		"files": PackedStringArray(),
		"old": PackedStringArray(),
	}
	var seconds: Variant = config.get_value("bake", "seconds", 0.0)
	if seconds is float:
		out.seconds = seconds
	for key: String in ["files", "old"]:
		var names: Variant = config.get_value("bake", key, PackedStringArray())
		if names is PackedStringArray:
			out[key] = names
	return out


static func listed(base: String) -> PackedStringArray:
	var found := record(base)
	if found.is_empty():
		return PackedStringArray()
	var out: PackedStringArray = found.files.duplicate()
	out.append_array(found.old)
	return out


# Whether the list is this resource's own, or one whose resource is gone.
static func is_owner(found: Dictionary, owner: String) -> bool:
	if found.owner == owner:
		return true
	var uid := _uid_of(owner)
	if not uid.is_empty() and uid == found.owner_uid:
		return true
	return not FileAccess.file_exists(found.owner)


# Why the files cannot be written, or "".
static func in_the_way(base: String, targets: PackedStringArray, owner: String) -> String:
	var found := record(base)
	if found.is_empty() and FileAccess.file_exists(base + _LIST):
		return "%s cannot be read. Delete it, and the files of that bake, to bake here again." % (base + _LIST)
	if not found.is_empty() and not is_owner(found, owner):
		return "%s writes to %s too. Give one of them another output_path." % [found.owner, base]
	var ours := listed(base)
	for path: String in targets:
		if DirAccess.dir_exists_absolute(path):
			return "%s is a folder." % path
		if FileAccess.file_exists(path) and path.get_file() not in ours:
			return "%s exists and was not written by this bake. Move it away, or set another output_path." % path
	return ""


static func size_of(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	return 0 if file == null else file.get_length()


# Writes the WAVs, the randomizers and the list. Returns why it could not, or "".
static func write(base: String, wavs: Array[Dictionary], randomize_takes: bool, info: Dictionary, owner: String) -> String:
	var folder := base.get_base_dir()
	if DirAccess.make_dir_recursive_absolute(folder) != OK:
		return "The folder %s cannot be made." % folder
	var contents: Dictionary = {} # path -> PackedByteArray
	var groups: Dictionary = {} # stem -> wav paths
	for item: Dictionary in wavs:
		contents[item.file] = _wav_bytes(item.wav)
		if randomize_takes:
			if not groups.has(item.stem):
				groups[item.stem] = []
			groups[item.stem].append(item.file)
	for stem: String in groups:
		contents[stem + ".tres"] = _randomizer_text(stem + ".tres", groups[stem]).to_utf8_buffer()
	var targets := PackedStringArray(contents.keys())
	# Again: a file may have appeared while the takes were rendered.
	var problem := in_the_way(base, targets, owner)
	if not problem.is_empty():
		return problem

	var names := PackedStringArray()
	for path: String in targets:
		names.append(path.get_file())
	var old := PackedStringArray()
	for name: String in listed(base):
		if name not in names and FileAccess.file_exists(folder.path_join(name)):
			old.append(name)
	var config := ConfigFile.new()
	config.set_value("bake", "owner", owner)
	config.set_value("bake", "owner_uid", _uid_of(owner))
	config.set_value("bake", "hash", info.hash)
	config.set_value("bake", "seconds", info.seconds)
	config.set_value("bake", "files", names)
	config.set_value("bake", "old", old)
	contents[base + _LIST] = config.encode_to_text().to_utf8_buffer()
	return _replace(contents)


# All of the files, or none: each is written beside its place first.
static func _replace(contents: Dictionary) -> String:
	var problem := ""
	for path: String in contents:
		for waiting: String in [path + _NEW, path + _OLD]:
			if FileAccess.file_exists(waiting) or DirAccess.dir_exists_absolute(waiting):
				return "%s is in the way, perhaps from a bake that was stopped. Delete it." % waiting
	var written := PackedStringArray()
	for path: String in contents:
		var file := FileAccess.open(path + _NEW, FileAccess.WRITE)
		if file == null:
			problem = "%s cannot be written (%s)." % [path, error_string(FileAccess.get_open_error())]
			break
		written.append(path)
		file.store_buffer(contents[path])
		file.flush()
		if file.get_error() != OK:
			problem = "%s cannot be written (%s)." % [path, error_string(file.get_error())]
			break
		file.close()
	var moved := PackedStringArray()
	var placed := PackedStringArray()
	if problem.is_empty():
		for path: String in contents:
			if FileAccess.file_exists(path):
				if DirAccess.rename_absolute(path, path + _OLD) != OK:
					problem = "%s cannot be replaced." % path
					break
				moved.append(path)
			if DirAccess.rename_absolute(path + _NEW, path) != OK:
				problem = "%s cannot be written." % path
				break
			placed.append(path)
	if not problem.is_empty():
		for path: String in placed:
			DirAccess.remove_absolute(path)
		for path: String in moved:
			DirAccess.rename_absolute(path + _OLD, path)
		for path: String in written:
			if FileAccess.file_exists(path + _NEW):
				DirAccess.remove_absolute(path + _NEW)
		return problem
	for path: String in moved:
		DirAccess.remove_absolute(path + _OLD)
	return ""


# AudioStreamWAV.save_to_wav() insists on the .wav ending and would be seen half written.
static func _wav_bytes(wav: AudioStreamWAV) -> PackedByteArray:
	var channels := 2 if wav.stereo else 1
	var data := wav.data
	var out := PackedByteArray()
	out.resize(44)
	for i in 4:
		out[i] = "RIFF".unicode_at(i)
		out[8 + i] = "WAVE".unicode_at(i)
		out[12 + i] = "fmt ".unicode_at(i)
		out[36 + i] = "data".unicode_at(i)
	out.encode_u32(4, 36 + data.size())
	out.encode_u32(16, 16)
	out.encode_u16(20, 1) # PCM
	out.encode_u16(22, channels)
	out.encode_u32(24, wav.mix_rate)
	out.encode_u32(28, wav.mix_rate * channels * 2)
	out.encode_u16(32, channels * 2)
	out.encode_u16(34, 16)
	out.encode_u32(40, data.size())
	out.append_array(data)
	return out


# Written as text: the WAVs need not be imported for it, and the uid of an existing file
# stays, which ResourceSaver outside the editor would not keep.
static func _randomizer_text(path: String, streams: Array) -> String:
	var uid := ""
	var kept := PackedStringArray()
	if FileAccess.file_exists(path):
		var before := FileAccess.get_file_as_string(path)
		var found := RegEx.create_from_string("^\\[gd_resource[^\\]]*uid=\"(uid://[a-z0-9]+)\"").search(before)
		if found != null:
			uid = found.get_string(1)
		for line: String in before.split("\n"):
			if _KEPT.any(func(key: String) -> bool: return line.begins_with(key)):
				kept.append(line)
	if uid.is_empty() and path.begins_with("res://"):
		uid = ResourceUID.id_to_text(ResourceUID.create_id())
	var out := "[gd_resource type=\"AudioStreamRandomizer\" format=3%s]\n\n" % ("" if uid.is_empty() else " uid=\"%s\"" % uid)
	for i in streams.size():
		out += "[ext_resource type=\"AudioStream\" path=\"%s\" id=\"%d\"]\n" % [String(streams[i]).c_escape(), i + 1]
	out += "\n[resource]\n"
	for line: String in kept:
		out += line + "\n"
	out += "streams_count = %d\n" % streams.size()
	for i in streams.size():
		out += "stream_%d/stream = ExtResource(\"%d\")\n" % [i, i + 1]
	return out


static func _uid_of(path: String) -> String:
	if path.is_empty() or not ResourceLoader.exists(path):
		return ""
	var id := ResourceLoader.get_resource_uid(path)
	return "" if id == ResourceUID.INVALID_ID else ResourceUID.id_to_text(id)


# Imports the WAVs, then has the randomizers read again. Outside the editor nothing to do.
static func tell_editor(base: String, targets: PackedStringArray) -> void:
	if not Engine.is_editor_hint() or not Engine.has_singleton("EditorInterface") or not base.begins_with("res://"):
		return
	var files: Object = Engine.get_singleton("EditorInterface").get_resource_filesystem()
	var wavs := PackedStringArray()
	var others := PackedStringArray([base + _LIST])
	for path: String in targets:
		(wavs if path.get_extension() == "wav" else others).append(path)
	# A folder the editor has not seen, or a scan under way: a scan finds and imports
	# everything, a little later.
	if files.is_scanning() or files.get_filesystem_path(base.get_base_dir()) == null:
		files.scan()
		return
	for path: String in wavs:
		files.update_file(path)
	files.reimport_files(wavs)
	for path: String in others:
		files.update_file(path)
		# One that is loaded, by a scene or the inspector, takes the new takes in place.
		if path.get_extension() != "tres" or not ResourceLoader.has_cached(path):
			continue
		var live := load(path) as AudioStreamRandomizer
		var fresh := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as AudioStreamRandomizer
		if live == null or fresh == null or live == fresh:
			continue
		live.streams_count = fresh.streams_count
		for i in fresh.streams_count:
			live.set_stream(i, fresh.get_stream(i))
		live.emit_changed()
