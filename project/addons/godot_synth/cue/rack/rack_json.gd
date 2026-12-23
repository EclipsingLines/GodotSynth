@tool
extends RefCounted
## Reads and writes a JSON object so that what was not changed stays as it was written.
##
## Godot's JSON turns every number into a float and writes its own layout. A catalog is also edited
## by hand, so this keeps the source text of every value: a value that is written again unchanged
## (whole instruments included) is copied from the source, and only what was edited is formatted
## anew, in the file's own indentation. Integers stay integers.

## Why the last [method parse] failed, or "".
var error: String = ""

var _text: String = ""
var _at: int = 0
var _chunks: Dictionary = {}   # "depth|value" -> source text
var _inline: Dictionary = {}   # "depth|type|key", "depth|type" -> whether such are on one line
var _indent: String = "  "
var _newline: String = "\n"
var _head: String = ""
var _tail: String = "\n"
var _source: String = ""
var _root_key: String = ""


## The object [param source] holds, or null (see [member error]).
func parse(source: String) -> Variant:
	error = ""
	_source = source
	_newline = "\r\n" if "\r\n" in source else "\n"
	_text = source.replace("\r\n", "\n")
	_chunks.clear()
	_inline.clear()
	var check := JSON.new()
	if check.parse(_text) != OK:
		error = "not valid JSON (line %d: %s)" % [check.get_error_line() + 1, check.get_error_message()]
		return null
	_indent = _detect_indent(_text)
	_at = 0
	_skip_space()
	_head = _text.left(_at)
	var value: Variant = _value(0)
	if not error.is_empty():
		return null
	var end := _at
	_skip_space()
	_tail = _text.substr(end)
	if _at < _text.length() or not value is Dictionary:
		error = "not a JSON object"
		return null
	_root_key = _key(value, 0)
	return value


## [param value] as the text of the file. The parsed value unchanged gives the parsed text.
func write(value: Dictionary) -> String:
	if not _source.is_empty() and _key(value, 0) == _root_key:
		return _source
	return (_head + _write(value, 0) + _tail).replace("\n", _newline)


static func _key(value: Variant, depth: int) -> String:
	return "%d|%s" % [depth, var_to_str(value)]


static func _detect_indent(text: String) -> String:
	for line: String in text.split("\n"):
		var bare := line.lstrip(" \t")
		if not bare.is_empty() and bare.length() < line.length():
			return line.left(line.length() - bare.length())
	return "  "


func _skip_space() -> void:
	while _at < _text.length() and _text[_at] in [" ", "\t", "\n", "\r"]:
		_at += 1


func _value(depth: int, under: String = "") -> Variant:
	if depth > 32 or _at >= _text.length():
		error = "nested too deeply" if depth > 32 else "unexpected end"
		return null
	var start := _at
	var value: Variant = null
	var c := _text[_at]
	if c == "{":
		value = _object(depth)
	elif c == "[":
		value = _array(depth)
	elif c == "\"":
		value = _string()
	elif _text.substr(_at, 4) == "true":
		value = true
		_at += 4
	elif _text.substr(_at, 5) == "false":
		value = false
		_at += 5
	elif _text.substr(_at, 4) == "null":
		_at += 4
	else:
		while _at < _text.length() and _text[_at] in "+-.eE0123456789":
			_at += 1
		var number := _text.substr(start, _at - start)
		if number.is_valid_int():
			value = number.to_int()
		elif number.is_valid_float():
			value = number.to_float()
		else:
			error = "cannot read '%s'" % _text.substr(start, 12)
			return null
	if not error.is_empty():
		return null
	var chunk := _text.substr(start, _at - start)
	var key := _key(value, depth)
	if not _chunks.has(key):
		_chunks[key] = chunk
	if (value is Dictionary or value is Array) and not value.is_empty():
		for kind: String in ["%d|%d|%s" % [depth, typeof(value), under], "%d|%d" % [depth, typeof(value)]]:
			if not _inline.has(kind):
				_inline[kind] = not "\n" in chunk
	return value


func _string() -> String:
	var start := _at
	_at += 1
	while _at < _text.length() and _text[_at] != "\"":
		_at += 2 if _text[_at] == "\\" else 1
	_at += 1
	var decoded: Variant = JSON.parse_string(_text.substr(start, _at - start))
	if not decoded is String:
		error = "cannot read a string"
		return ""
	return decoded


func _object(depth: int) -> Dictionary:
	var out: Dictionary = {}
	_at += 1
	while error.is_empty():
		_skip_space()
		if _at < _text.length() and _text[_at] == "}":
			_at += 1
			break
		if _at >= _text.length() or _text[_at] != "\"":
			error = "expected a key"
			break
		var key := _string()
		if out.has(key):
			# Saving would drop one of the two.
			error = "the key '%s' is there twice in one object" % key
			break
		_skip_space()
		if _at >= _text.length() or _text[_at] != ":":
			error = "expected ':'"
			break
		_at += 1
		_skip_space()
		out[key] = _value(depth + 1, key)
		if not error.is_empty():
			break
		_skip_space()
		if _at < _text.length() and _text[_at] == ",":
			_at += 1
		elif _at >= _text.length() or _text[_at] != "}":
			error = "expected ',' or '}'"
	return out


func _array(depth: int) -> Array:
	var out: Array = []
	_at += 1
	while error.is_empty():
		_skip_space()
		if _at < _text.length() and _text[_at] == "]":
			_at += 1
			break
		out.append(_value(depth + 1))
		if not error.is_empty():
			break
		_skip_space()
		if _at < _text.length() and _text[_at] == ",":
			_at += 1
		elif _at >= _text.length() or _text[_at] != "]":
			error = "expected ',' or ']'"
	return out


func _write(value: Variant, depth: int, under: String = "") -> String:
	var chunk: Variant = _chunks.get(_key(value, depth))
	if chunk != null:
		return chunk
	if not (value is Dictionary or value is Array):
		return JSON.stringify(value)
	var open := "{" if value is Dictionary else "["
	var close := "}" if value is Dictionary else "]"
	if value.is_empty():
		return open + close
	var inline := _is_inline(value, depth, under)
	var parts := PackedStringArray()
	if value is Dictionary:
		for key: Variant in value:
			parts.append(JSON.stringify(str(key)) + ": " + _write(value[key], depth + 1, str(key)))
	else:
		for item: Variant in value:
			parts.append(_write(item, depth + 1))
	if inline:
		return open + ", ".join(parts) + close
	var pad := _indent.repeat(depth + 1)
	return open + "\n" + pad + (",\n" + pad).join(parts) + "\n" + _indent.repeat(depth) + close


func _is_inline(value: Variant, depth: int, under: String) -> bool:
	var seen: Variant = _inline.get("%d|%d|%s" % [depth, typeof(value), under],
			_inline.get("%d|%d" % [depth, typeof(value)]))
	if seen != null:
		return seen
	var items: Array = value.values() if value is Dictionary else value
	for item: Variant in items:
		if item is Dictionary or item is Array:
			return false
	# The layout of the built-in catalog: tags and each control on one line.
	return value is Array or depth >= 3
