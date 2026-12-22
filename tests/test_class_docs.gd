extends SceneTree
# Class reference coverage: every class the extension registers has an XML file
# in doc_classes/, the classes people use directly are fully described, and no
# XML file describes a class or member that no longer exists.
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
]
const HOW_TO_ADD: String = "run `godot --headless --path project --doctool .. --gdextension-docs`, " \
		+ "then fill in the descriptions in doc_classes/%s.xml and add an [icons] line to godot_synth.gdextension"
const SECTIONS: Dictionary = {
	"method": "methods/method",
	"member": "members/member",
	"signal": "signals/signal",
	"constant": "constants/constant",
}

var failures: Array[String] = []


func check(name: String, problems: Array[String]) -> void:
	if problems.is_empty():
		print("PASS " + name)
		return
	for problem: String in problems:
		print("FAIL " + name + ": " + problem)
	failures.append(name)


# Returns {"brief": String, "method": {name: description}, "member": ..., ...},
# or an empty Dictionary if the file cannot be parsed. Members that only
# override an inherited default are left out: they carry no description.
func read_xml(path: String) -> Dictionary:
	var parser := XMLParser.new()
	if parser.open(path) != OK:
		return {}
	var doc: Dictionary = {"name": "", "brief": "", "method": {}, "member": {}, "signal": {}, "constant": {}}
	var stack: Array[String] = []
	var kind: String = ""
	var item: String = ""
	while true:
		var error: Error = parser.read()
		if error == ERR_FILE_EOF:
			break
		if error != OK:
			return {}
		match parser.get_node_type():
			XMLParser.NODE_ELEMENT:
				var element: String = parser.get_node_name()
				if element == "class":
					doc["name"] = parser.get_named_attribute_value_safe("name")
				for section: String in SECTIONS:
					if element == section and not stack.is_empty() and SECTIONS[section] == stack.back() + "/" + element:
						if not parser.has_attribute("overrides"):
							kind = section
							item = parser.get_named_attribute_value("name")
							doc[kind][item] = ""
				if parser.is_empty():
					if element == item:
						item = ""
				else:
					stack.append(element)
			XMLParser.NODE_ELEMENT_END:
				var closed: String = stack.pop_back()
				if closed == kind:
					kind = ""
					item = ""
			XMLParser.NODE_TEXT:
				var text: String = parser.get_node_data().strip_edges()
				if text.is_empty() or stack.is_empty():
					continue
				if stack.back() == "brief_description":
					doc["brief"] += text
				elif not item.is_empty() and (stack.back() == "description" or stack.back() == kind):
					# Skip the class description: it has no item.
					doc[kind][item] += text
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
		out["method"][method["name"]] = accessors.has(method["name"])
	for info: Dictionary in ClassDB.class_get_signal_list(cls, true):
		out["signal"][info["name"]] = true
	for constant: String in ClassDB.class_get_integer_constant_list(cls, true):
		out["constant"][constant] = true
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
	var no_brief: Array[String] = []
	var undescribed: Array[String] = []
	var unlisted: Array[String] = []
	var stale: Array[String] = []

	for cls: String in classes:
		var path: String = folder.path_join(cls + ".xml")
		if not FileAccess.file_exists(path):
			missing.append("%s has no documentation; %s" % [cls, HOW_TO_ADD % cls])
			continue
		var doc: Dictionary = read_xml(path)
		if doc.is_empty() or doc["name"] != cls:
			stale.append(cls + ".xml cannot be parsed or names another class")
			continue
		if (doc["brief"] as String).is_empty():
			no_brief.append(cls + " has an empty brief_description")

		var actual: Dictionary = declared(cls)
		for kind: String in SECTIONS:
			for item: String in doc[kind]:
				if not actual[kind].has(item):
					stale.append("%s.xml describes %s '%s', which does not exist" % [cls, kind, item])
				elif is_user_facing(cls) and (doc[kind][item] as String).is_empty():
					undescribed.append("%s %s '%s' has an empty description" % [cls, kind, item])
			if not is_user_facing(cls):
				continue
			for item: String in actual[kind]:
				# Property setters and getters are documented by their property.
				var is_accessor: bool = kind == "method" and actual[kind][item]
				# Overrides of an inherited property are not listed as new ones.
				var inherited: bool = kind == "member" and ClassDB.class_get_property_list(ClassDB.get_parent_class(cls)).any(
						func(p: Dictionary) -> bool: return p["name"] == item)
				if not doc[kind].has(item) and not is_accessor and not inherited:
					unlisted.append("%s %s '%s' is not in the XML; %s" % [cls, kind, item, HOW_TO_ADD % cls])

	var dir := DirAccess.open(folder)
	if dir == null:
		stale.append("cannot open " + folder)
	else:
		for file: String in dir.get_files():
			if file.ends_with(".xml") and not classes.has(file.get_basename()):
				stale.append(file + " describes a class that is not registered; delete it")

	check("every_class_has_xml", missing)
	check("brief_descriptions", no_brief)
	check("member_descriptions", undescribed)
	check("members_listed", unlisted)
	check("nothing_stale", stale)
	quit(0 if failures.is_empty() else 1)
