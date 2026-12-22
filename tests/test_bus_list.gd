extends SceneTree
# A configuration and a player list the audio buses in the inspector, so they have to announce a
# changed bus layout and a renamed bus, and let go of the AudioServer when they are freed.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_bus_list.gd

const SIGNALS: Array[String] = ["bus_renamed", "bus_layout_changed"]

var failures := 0

func check(name: String, ok: bool, detail: String) -> void:
	print("%s %s: %s" % ["PASS" if ok else "FAIL", name, detail])
	if not ok:
		failures += 1

func connections() -> Array[int]:
	var counts: Array[int] = []
	for name in SIGNALS:
		counts.append(AudioServer.get_signal_connection_list(name).size())
	return counts

# In its own function, so that no local keeps the object alive afterwards.
func use(cls: String) -> void:
	var object: Object = ClassDB.instantiate(cls)
	var calls := [0]
	object.property_list_changed.connect(func() -> void: calls[0] += 1)
	AudioServer.set_bus_name(1, "Renamed for " + cls)
	check("%s follows a renamed bus" % cls, calls[0] > 0, "%d updates" % calls[0])
	calls[0] = 0
	AudioServer.bus_layout_changed.emit()
	check("%s follows a changed bus layout" % cls, calls[0] > 0, "%d updates" % calls[0])
	if object is Node:
		object.free()

func _initialize() -> void:
	AudioServer.add_bus()
	for cls: String in ["VASynthConfiguration", "AudioSynthPlayer"]:
		var before := connections()
		use(cls)
		var after := connections()
		check("%s lets go of the AudioServer when freed" % cls, after == before, "%s connections before, %s after" % [before, after])
	print("ALL PASS" if failures == 0 else "FAILED: %d" % failures)
	quit(0 if failures == 0 else 1)
