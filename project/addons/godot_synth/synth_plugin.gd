@tool
extends EditorPlugin

const RELEASES_URL: String = "https://github.com/EclipsingLines/GodotSynth/releases"
const BUILD_URL: String = "https://github.com/EclipsingLines/GodotSynth#building-from-source"

var modulated_parameter_inspector: EditorInspectorPlugin
var lfo_inspector: EditorInspectorPlugin
var adsr_inspector: EditorInspectorPlugin
var missing_library_dialog: AcceptDialog


func _enter_tree() -> void:
	# The inspector scripts use the extension's classes, so they only parse when
	# the native library is loaded. Check before loading any of them.
	if not ClassDB.class_exists("AudioSynthPlayer"):
		_report_missing_library()
		return

	# Create the inspector plugins
	modulated_parameter_inspector = load("res://addons/godot_synth/inspectors/modulated_parameter_inspector_plugin.gd").new()
	lfo_inspector = load("res://addons/godot_synth/inspectors/lfo_inspector_plugin.gd").new()
	adsr_inspector = load("res://addons/godot_synth/inspectors/adsr_inspector_plugin.gd").new()

	# Add the inspector plugins
	add_inspector_plugin(modulated_parameter_inspector)
	add_inspector_plugin(lfo_inspector)
	add_inspector_plugin(adsr_inspector)


func _exit_tree() -> void:
	# Clean-up. Everything is null when the library was missing.
	for inspector: EditorInspectorPlugin in [modulated_parameter_inspector, lfo_inspector, adsr_inspector]:
		if inspector != null:
			remove_inspector_plugin(inspector)

	modulated_parameter_inspector = null
	lfo_inspector = null
	adsr_inspector = null

	if missing_library_dialog != null:
		missing_library_dialog.queue_free()
		missing_library_dialog = null


func _report_missing_library() -> void:
	# No window in a headless run (CI, command-line import or export).
	if DisplayServer.get_name() == "headless":
		return

	missing_library_dialog = AcceptDialog.new()
	missing_library_dialog.title = "Godot Synth: native library missing"
	# Not exclusive: the editor may already show an exclusive window at startup.
	missing_library_dialog.exclusive = false

	var box: VBoxContainer = VBoxContainer.new()
	var message: Label = Label.new()
	message.text = "The Godot Synth native library is not loaded, so the addon is inactive.\n\n" \
			+ "Download a release (it includes the library) or build the library from source,\n" \
			+ "then restart the editor.\n\n" \
			+ "Other script errors that mention Godot Synth classes are expected\n" \
			+ "until the library is installed."
	box.add_child(message)
	box.add_child(_make_link("Releases page", RELEASES_URL))
	box.add_child(_make_link("Build instructions", BUILD_URL))
	missing_library_dialog.add_child(box)

	EditorInterface.get_base_control().add_child(missing_library_dialog)
	# Deferred so the editor window is ready to position the dialog.
	missing_library_dialog.popup_centered.call_deferred()


func _make_link(text: String, url: String) -> LinkButton:
	var link: LinkButton = LinkButton.new()
	link.text = text
	link.uri = url
	link.tooltip_text = url
	return link
