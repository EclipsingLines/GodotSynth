extends SceneTree
# Class reference coverage: every class the extension registers has an XML file
# in doc_classes/ with a description and an entry for each member, and an icon
# in [icons] of the .gdextension file. The classes people use directly have
# every member described, the types, parameters, plain defaults and constant
# values match the class, and nothing describes a class or member that no longer
# exists.
# Run: Godot --headless --path project -s ../tests/test_class_docs.gd
# Exits with code 0 when every check passes, 1 otherwise.

# Classes that need a description for every member. Subclasses of these are
# included automatically, so a new effect or modulation source is covered.
const USER_FACING_BASES: Array[String] = [
	"SynthAudioEffect", "ModulationSource", "SynthConfiguration",
]
const USER_FACING: Array[String] = [
	"AudioSynthPlayer", "SynthNoteContext", "ModulatedParameter", "EffectChain",
	"SynthOfflineRenderer", "SynthOfflineMixer", "WaveHelperCache", "PitchHelper",
	"BPMManager", "BPMEvent",
]
# Printed once under each failing check that doctool can repair.
const REGENERATE: String = "to update the XML: (1) build first (python -m SCons target=template_debug), " \
		+ "or doctool does not see your change; (2) from the repository root run " \
		+ "`godot --headless --path project --doctool .. --gdextension-docs`; " \
		+ "(3) fill in the empty descriptions in doc_classes/; (4) in `git diff doc_classes`, remove the " \
		+ "long default=\"{...Object(ModulatedParameter...\" that step 2 adds to `parameters` in SynthConfiguration.xml " \
		+ "and ResonatorSynthConfiguration.xml"
const WRITE_TEXT: String = "open the named file in doc_classes/ and write the text between the tags; " \
		+ "no build or doctool run is needed for text, but the library has to be rebuilt to show it in the editor"
# Defaults of these types print the same way every time, so they are compared.
const PLAIN_TYPES: Array[int] = [
	TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING, TYPE_STRING_NAME,
	TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_COLOR,
]
# Defaults that only exist inside the editor: a new configuration gets its
# parameters there, so doctool reads 0.5 and a test run reads 0.
const EDITOR_DEFAULTS: Array[String] = [
	"VASynthConfiguration.pulse_width", "VASynthConfiguration.waveform",
]
const SECTIONS: Dictionary = {
	"method": "methods/method",
	"member": "members/member",
	"signal": "signals/signal",
	"constant": "constants/constant",
}

var failures: Array[String] = []


func check(name: String, problems: Array[String], fix: String) -> void:
	if problems.is_empty():
		print("PASS " + name)
		return
	# The fix comes first: verify.sh shows only the start of a long list.
	print("FAIL " + name + ": how to fix: " + fix)
	for problem: String in problems:
		print("FAIL " + name + ": " + problem)
	failures.append(name)


# Returns {"name": String, "brief": String, "description": String,
# "method": {name: entry}, "member": ..., "signal": ..., "constant": ...}, or an
# empty Dictionary if the file cannot be parsed. An entry holds the attributes
# of its element, "text", "params" and "return". A member with an "overrides"
# attribute only changes an inherited default and carries no text.
func read_xml(path: String) -> Dictionary:
	var parser := XMLParser.new()
	if parser.open(path) != OK:
		return {}
	var doc: Dictionary = {"name": "", "brief": "", "description": "",
			"method": {}, "member": {}, "signal": {}, "constant": {}}
	var stack: Array[String] = []
	var kind: String = ""
	var entry: Dictionary = {}
	while true:
		var error: Error = parser.read()
		if error == ERR_FILE_EOF:
			break
		if error != OK:
			return {}
		match parser.get_node_type():
			XMLParser.NODE_ELEMENT:
				var element: String = parser.get_node_name()
				var attributes: Dictionary = {}
				for i: int in parser.get_attribute_count():
					attributes[parser.get_attribute_name(i)] = parser.get_attribute_value(i).xml_unescape()
				if element == "class":
					doc["name"] = attributes.get("name", "")
				for section: String in SECTIONS:
					if not stack.is_empty() and SECTIONS[section] == stack.back() + "/" + element:
						kind = section
						entry = attributes
						entry.merge({"text": "", "params": [], "return": {}})
						doc[kind][attributes.get("name", "")] = entry
				if element == "param" and not kind.is_empty():
					entry["params"].append(attributes)
				elif element == "return" and not kind.is_empty():
					entry["return"] = attributes
				if parser.is_empty():
					if element == kind:
						kind = ""
				else:
					stack.append(element)
			XMLParser.NODE_ELEMENT_END:
				if stack.pop_back() == kind:
					kind = ""
			XMLParser.NODE_TEXT:
				var text: String = parser.get_node_data().strip_edges()
				if text.is_empty() or stack.is_empty():
					continue
				if kind.is_empty():
					if stack.back() == "brief_description":
						doc["brief"] += text
					elif stack.back() == "description":
						doc["description"] += text
				elif stack.back() == "description" or stack.back() == kind:
					entry["text"] += text
	return doc


# What ClassDB says the class itself declares, by kind.
func declared(cls: String) -> Dictionary:
	var out: Dictionary = {"method": {}, "member": {}, "signal": {}, "constant": {}}
	var accessors: Dictionary = {}
	for property: Dictionary in ClassDB.class_get_property_list(cls, true):
		if property["usage"] & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			continue
		var name: String = property["name"]
		out["member"][name] = true
		accessors[str(ClassDB.class_get_property_setter(cls, name))] = true
		accessors[str(ClassDB.class_get_property_getter(cls, name))] = true
	for method: Dictionary in ClassDB.class_get_method_list(cls, true):
		# A leading underscore is for the tests only, and doctool leaves it out.
		if not str(method["name"]).begins_with("_"):
			out["method"][method["name"]] = accessors.has(method["name"])
	for info: Dictionary in ClassDB.class_get_signal_list(cls, true):
		out["signal"][info["name"]] = true
	for constant: String in ClassDB.class_get_integer_constant_list(cls, true):
		out["constant"][constant] = true
	return out


# The type as doctool writes it.
func type_name(info: Dictionary) -> String:
	match info["type"] as int:
		TYPE_NIL:
			return "Variant" if info["usage"] & PROPERTY_USAGE_NIL_IS_VARIANT else "void"
		TYPE_OBJECT:
			return str(info["class_name"]) if not str(info["class_name"]).is_empty() else "Object"
		TYPE_ARRAY:
			if info["hint"] == PROPERTY_HINT_ARRAY_TYPE:
				return str(info["hint_string"]) + "[]"
	return type_string(info["type"])


# Problem text if the XML default differs from the real one, else "". A real
# default of null means there is none to read (abstract class, object property).
func default_problem(written: Variant, real: Variant) -> String:
	if not PLAIN_TYPES.has(typeof(real)):
		return ""
	if written == null:
		return "has no default= in the XML, the class says %s" % var_to_str(real)
	var value: Variant = str_to_var(written)
	var same: bool = typeof(value) == typeof(real) and value == real
	if typeof(real) == TYPE_FLOAT and typeof(value) in [TYPE_INT, TYPE_FLOAT]:
		same = is_equal_approx(value, real)
	return "" if same else "has default=%s in the XML, the class says %s" % [written, var_to_str(real)]


# ClassDB lists a class before its parents, so the first entry of a name is the
# one the class itself declares (ModulatedParameter.duplicate, for example).
func by_name(list: Array[Dictionary]) -> Dictionary:
	var out: Dictionary = {}
	for info: Dictionary in list:
		if not out.has(info["name"]):
			out[info["name"]] = info
	return out


# Differences in types, parameter names and defaults between XML and class.
func mismatches(cls: String, doc: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var properties: Dictionary = by_name(ClassDB.class_get_property_list(cls))
	var methods: Dictionary = by_name(ClassDB.class_get_method_list(cls))
	var signals: Dictionary = by_name(ClassDB.class_get_signal_list(cls))

	for item: String in doc["member"]:
		if not properties.has(item):
			continue
		var entry: Dictionary = doc["member"][item]
		var where: String = "%s.xml member '%s' " % [cls, item]
		# Doctool takes the type from the getter when there is one.
		var getter: String = str(ClassDB.class_get_property_getter(cls, item))
		var expected: String = type_name(methods[getter]["return"] if methods.has(getter) else properties[item])
		if entry.get("type", "") != expected:
			out.append(where + "has type %s, the class says %s" % [entry.get("type", ""), expected])
		if ClassDB.can_instantiate(cls) and not EDITOR_DEFAULTS.has(cls + "." + item):
			var real: Variant = ClassDB.class_get_property_default_value(cls, item)
			var problem: String = default_problem(entry.get("default"), real)
			if not problem.is_empty():
				out.append(where + problem)
		if str(entry.get("default", "")).contains("Object("):
			out.append(where + "has a default= holding whole objects; delete that attribute")

	# A changed default of an inherited member has its own "overrides" line.
	var parent: String = ClassDB.get_parent_class(cls)
	if ClassDB.can_instantiate(cls) and ClassDB.can_instantiate(parent):
		for property: Dictionary in ClassDB.class_get_property_list(parent):
			var item: String = property["name"]
			if doc["member"].has(item) or EDITOR_DEFAULTS.has(cls + "." + item):
				continue
			var real: Variant = ClassDB.class_get_property_default_value(cls, item)
			if PLAIN_TYPES.has(typeof(real)) and real != ClassDB.class_get_property_default_value(parent, item):
				out.append("%s.xml lacks the line for member '%s', whose default differs from %s's" % [cls, item, parent])

	for item: String in doc["constant"]:
		if ClassDB.class_has_integer_constant(cls, item):
			var value: int = ClassDB.class_get_integer_constant(cls, item)
			if str(doc["constant"][item].get("value", "")) != str(value):
				out.append("%s.xml constant '%s' has value=%s, the class says %d"
						% [cls, item, doc["constant"][item].get("value", ""), value])

	for kind: String in ["method", "signal"]:
		var real_list: Dictionary = methods if kind == "method" else signals
		for item: String in doc[kind]:
			if not real_list.has(item):
				continue
			var entry: Dictionary = doc[kind][item]
			var info: Dictionary = real_list[item]
			var where: String = "%s.xml %s '%s' " % [cls, kind, item]
			var args: Array = info["args"]
			var params: Array = entry["params"]
			if args.size() != params.size():
				out.append(where + "lists %d parameters, the class has %d" % [params.size(), args.size()])
				continue
			var first_default: int = args.size() - (info.get("default_args", []) as Array).size()
			for i: int in args.size():
				var written: String = "%s: %s" % [params[i].get("name", ""), params[i].get("type", "")]
				var real: String = "%s: %s" % [args[i]["name"], type_name(args[i])]
				if written != real:
					out.append(where + "has parameter '%s', the class says '%s'" % [written, real])
				if i >= first_default:
					var problem: String = default_problem(params[i].get("default"), info["default_args"][i - first_default])
					if not problem.is_empty():
						out.append(where + "parameter '%s' " % args[i]["name"] + problem)
			if kind == "method":
				var returned: String = entry["return"].get("type", "void")
				if returned != type_name(info["return"]):
					out.append(where + "returns %s, the class says %s" % [returned, type_name(info["return"])])
	return out


func is_user_facing(cls: String) -> bool:
	if USER_FACING.has(cls):
		return true
	for base: String in USER_FACING_BASES:
		if cls == base or ClassDB.is_parent_class(cls, base):
			return true
	return false


func _initialize() -> void:
	var classes: Array[String] = []
	for cls: String in ClassDB.get_class_list():
		if ClassDB.class_get_api_type(cls) == ClassDB.API_EXTENSION:
			classes.append(cls)
	classes.sort()
	# A wrong api_type or an unloaded library must not pass with nothing checked.
	if not classes.has("AudioSynthPlayer"):
		print("FAIL class_docs: the extension's classes are not registered")
		quit(1)
		return

	var folder: String = ProjectSettings.globalize_path("res://").path_join("../doc_classes").simplify_path()
	var missing: Array[String] = []
	var no_text: Array[String] = []
	var undescribed: Array[String] = []
	var unlisted: Array[String] = []
	var wrong: Array[String] = []
	var stale: Array[String] = []

	for cls: String in classes:
		var path: String = folder.path_join(cls + ".xml")
		if not FileAccess.file_exists(path):
			missing.append("%s has no doc_classes/%s.xml; after creating it, also add %s to [icons] in "
					% [cls, cls, cls] + "project/addons/godot_synth/godot_synth.gdextension")
			continue
		var doc: Dictionary = read_xml(path)
		if doc.is_empty() or doc["name"] != cls:
			stale.append(cls + ".xml cannot be parsed or names another class")
			continue
		for part: Array in [["brief", "brief_description"], ["description", "description"]]:
			if (doc[part[0]] as String).is_empty():
				no_text.append("%s.xml has an empty <%s> for the class" % [cls, part[1]])

		var actual: Dictionary = declared(cls)
		for kind: String in SECTIONS:
			for item: String in doc[kind]:
				var entry: Dictionary = doc[kind][item]
				if entry.has("overrides"):
					if not ClassDB.class_get_property_list(cls).any(
							func(p: Dictionary) -> bool: return p["name"] == item):
						stale.append("%s.xml overrides %s '%s', which does not exist" % [cls, kind, item])
				elif not actual[kind].has(item):
					stale.append("%s.xml describes %s '%s', which does not exist" % [cls, kind, item])
				elif is_user_facing(cls) and (entry["text"] as String).is_empty():
					undescribed.append("%s.xml %s '%s' has an empty description" % [cls, kind, item])
			for item: String in actual[kind]:
				# Property setters and getters are documented by their property.
				var is_accessor: bool = kind == "method" and actual[kind][item]
				# Overrides of an inherited property are not listed as new ones.
				var inherited: bool = kind == "member" and ClassDB.class_get_property_list(ClassDB.get_parent_class(cls)).any(
						func(p: Dictionary) -> bool: return p["name"] == item)
				if not doc[kind].has(item) and not is_accessor and not inherited:
					unlisted.append("%s %s '%s' is not in doc_classes/%s.xml" % [cls, kind, item, cls])
		wrong.append_array(mismatches(cls, doc))

	var no_icon: Array[String] = []
	var extension := ConfigFile.new()
	extension.load("res://addons/godot_synth/godot_synth.gdextension")
	for cls: String in classes:
		var icon: String = extension.get_value("icons", cls, "")
		if icon.is_empty() or not FileAccess.file_exists(icon):
			no_icon.append("%s has no icon in [icons], or its file does not exist" % cls)

	var dir := DirAccess.open(folder)
	if dir == null:
		stale.append("cannot open " + folder)
	else:
		for file: String in dir.get_files():
			if file.ends_with(".xml") and not classes.has(file.get_basename()):
				stale.append(file + " describes a class that is not registered")

	check("every_class_has_xml", missing, REGENERATE)
	check("every_class_has_icon", no_icon, "add a line for the class to [icons] in "
			+ "project/addons/godot_synth/godot_synth.gdextension")
	check("class_descriptions", no_text, WRITE_TEXT)
	check("member_descriptions", undescribed, WRITE_TEXT)
	check("members_listed", unlisted, REGENERATE)
	check("types_and_defaults", wrong, REGENERATE)
	check("nothing_stale", stale, "delete the XML file of a removed class; for a removed member, " + REGENERATE)
	quit(0 if failures.is_empty() else 1)
