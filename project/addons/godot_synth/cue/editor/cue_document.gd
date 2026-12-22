@tool
extends RefCounted
## One .cue file on disk: what it holds, and how to write it back without
## changing anything that was not edited (line endings, byte order mark).

enum DiskState { SAME, CHANGED, MISSING }

var path: String
var eol: String = "\n"
var bom: bool = false
## The file is not plain UTF-8 text, so writing it back would damage it.
var lossy: bool = false
## The bytes of the file as last read or written.
var bytes: PackedByteArray = PackedByteArray()


func _init(p_path: String) -> void:
	path = p_path


## Reads the file. Returns false when it cannot be read.
func read() -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	bytes = file.get_buffer(file.get_length())
	bom = bytes.size() >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
	var body := bytes.slice(3) if bom else bytes
	var raw := body.get_string_from_utf8()
	lossy = raw.to_utf8_buffer() != body
	# A file with mixed line endings is written back with the more common one.
	var crlf := raw.count("\r\n")
	eol = "\r\n" if crlf > 0 and crlf * 2 >= raw.count("\n") else "\n"
	return true


## The text for an editor: line endings are "\n".
func get_text() -> String:
	var body := bytes.slice(3) if bom else bytes
	return body.get_string_from_utf8().replace("\r\n", "\n")


func disk_state() -> DiskState:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return DiskState.CHANGED if FileAccess.file_exists(path) else DiskState.MISSING
	return DiskState.SAME if file.get_buffer(file.get_length()) == bytes else DiskState.CHANGED


func write(text: String) -> Error:
	var out := PackedByteArray([0xEF, 0xBB, 0xBF]) if bom else PackedByteArray()
	out.append_array((text.replace("\n", eol) if eol != "\n" else text).to_utf8_buffer())
	var dir := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		DirAccess.make_dir_recursive_absolute(dir)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_buffer(out)
	var error := file.get_error()
	file.close()
	if error == OK:
		bytes = out
	return error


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
