@tool
extends RefCounted
## One .cue file on disk: what it holds, and how to write it back without
## changing anything that was not edited (line endings, byte order mark).

enum DiskState { SAME, CHANGED, MISSING }

const RENAME_TRIES: int = 4

## Stand-ins for the two steps of write() that can fail, for tests:
## func(path: String, bytes: PackedByteArray) -> void and
## func(from: String, to: String) -> Error.
static var store_hook: Callable
static var rename_hook: Callable

var path: String
var eol: String = "\n"
var bom: bool = false
## The file is not plain UTF-8 text, so writing it back would damage it.
var lossy: bool = false
## The bytes of the file as last read or written.
var bytes: PackedByteArray = PackedByteArray()
## After a failed write(): the copy of the text that was left on disk, if any.
var kept_copy: String = ""


func _init(p_path: String) -> void:
	path = p_path


## Reads the file. Returns false when it cannot be read.
func read() -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	set_bytes(file.get_buffer(file.get_length()))
	var body := bytes.slice(3) if bom else bytes
	var raw := body.get_string_from_utf8()
	# A text control drops a "\r" that is not part of "\r\n".
	lossy = raw.to_utf8_buffer() != body or "\r" in raw.replace("\r\n", "\n")
	return true


## Takes these as the bytes of the file, with their line endings and byte order
## mark. Does not set `lossy`, which is about what is really on disk.
func set_bytes(p_bytes: PackedByteArray) -> void:
	bytes = p_bytes
	bom = bytes.size() >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
	# A file with mixed line endings is written back with the more common one.
	var raw := (bytes.slice(3) if bom else bytes).get_string_from_utf8()
	var crlf := raw.count("\r\n")
	eol = "\r\n" if crlf > 0 and crlf * 2 >= raw.count("\n") else "\n"


## The text for an editor: line endings are "\n".
func get_text() -> String:
	var body := bytes.slice(3) if bom else bytes
	return body.get_string_from_utf8().replace("\r\n", "\n").replace("\r", "")


func disk_state() -> DiskState:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return DiskState.CHANGED if FileAccess.file_exists(path) else DiskState.MISSING
	return DiskState.SAME if file.get_buffer(file.get_length()) == bytes else DiskState.CHANGED


## Writes the text to a new file next to this one, reads it back, and only then
## renames it over the old one: a full disk shows only when a file is closed,
## which FileAccess does not report. On failure the old file is left alone.
func write(text: String) -> Error:
	kept_copy = ""
	var out := PackedByteArray([0xEF, 0xBB, 0xBF]) if bom else PackedByteArray()
	out.append_array((text.replace("\n", eol) if eol != "\n" else text).to_utf8_buffer())
	var dir := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		DirAccess.make_dir_recursive_absolute(dir)
	var target := _link_target(path)
	var existed := FileAccess.file_exists(target)
	var temp := _temp_path(target)
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	if store_hook.is_valid():
		file.close()
		store_hook.call(temp, out)
	else:
		file.store_buffer(out)
		file.close()
	if not FileAccess.file_exists(temp) or FileAccess.get_file_as_bytes(temp) != out:
		DirAccess.remove_absolute(temp)
		return ERR_FILE_CANT_WRITE
	if existed:
		var mode := FileAccess.get_unix_permissions(target)
		if mode != 0:
			FileAccess.set_unix_permissions(temp, mode)
	var error := _rename(temp, target)
	# On Windows a rename deletes the old file first, so it can be gone although
	# the rename failed. Then the copy must not be deleted.
	var tries := 1
	while error != OK and existed and not FileAccess.file_exists(target) and tries < RENAME_TRIES:
		OS.delay_msec(50)
		error = _rename(temp, target)
		tries += 1
	if error != OK:
		if existed and not FileAccess.file_exists(target):
			kept_copy = temp
		else:
			DirAccess.remove_absolute(temp)
		return error
	bytes = out
	return OK


# A symbolic link stays one: the file it points to is written.
static func _link_target(from: String) -> String:
	var target := from
	for i: int in 32:
		var dir := DirAccess.open(target.get_base_dir())
		if dir == null or not dir.is_link(target):
			break
		var next := dir.read_link(target)
		if next.is_empty():
			break
		target = target.get_base_dir().path_join(next) if next.is_relative_path() else next
	return target


# A name no other save uses. The leading dot keeps it out of the FileSystem dock,
# and it does not end in ".cue", so a leftover is never taken for a cue.
static func _temp_path(target: String) -> String:
	var stem := target.get_base_dir().path_join(".%s.%d" % [target.get_file().left(40), OS.get_process_id()])
	var id := Time.get_ticks_usec()
	while FileAccess.file_exists("%s-%d.saving" % [stem, id]):
		id += 1
	return "%s-%d.saving" % [stem, id]


static func _rename(from: String, to: String) -> Error:
	if rename_hook.is_valid():
		return rename_hook.call(from, to)
	return DirAccess.rename_absolute(from, to)


func is_read_only() -> bool:
	if not FileAccess.file_exists(path):
		return false
	if FileAccess.get_read_only_attribute(path):
		return true
	# Zero where the platform has no Unix permissions.
	var mode := FileAccess.get_unix_permissions(path)
	var write_bits := FileAccess.UNIX_WRITE_OWNER | FileAccess.UNIX_WRITE_GROUP | FileAccess.UNIX_WRITE_OTHER
	if mode != 0 and (mode & write_bits) == 0:
		return true
	# Opening for read and write neither truncates nor touches the file.
	return FileAccess.open(path, FileAccess.READ_WRITE) == null
