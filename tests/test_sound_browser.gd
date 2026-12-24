extends SceneTree
# The Sounds dock: the index, copies, the panel and what it plays, and one run in a real
# editor on a throwaway project. Writes to res://_tmp_sound_browser/ and user://.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_sound_browser.gd

const Index = preload("res://addons/godot_synth/browser/sound_index.gd")
const PanelScript = preload("res://addons/godot_synth/browser/sound_panel.gd")
const PlayerScript = preload("res://addons/godot_synth/browser/sound_player.gd")

const ADDON := "res://addons/godot_synth"
const DIR := "res://_tmp_sound_browser"
const EDITOR_DIR := "user://test_sound_browser_editor"
const BASS := ADDON + "/presets/synth/bass.tres"
const BELL := ADDON + "/presets/struck/bell.tres"
const COIN := ADDON + "/sfx/recipes/coin.tres"
const PAD := DIR + "/soft pad.tres"
const MINE := DIR + "/Laser Zap.tres"
const BROKEN := DIR + "/broken.tres"
const OTHER := DIR + "/curve.tres"

var failures: Array[String] = []
var reads: Array[String] = []


func check(name: String, ok: bool, detail: String = "") -> void:
	print(("PASS " if ok else "FAIL ") + name + ("" if ok else ": " + detail))
	if not ok:
		failures.append(name)


func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func remove_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir := DirAccess.open(path)
	dir.include_hidden = true
	for name: String in dir.get_files():
		dir.remove(name)
	for name: String in dir.get_directories():
		if dir.is_link(name):
			dir.remove(name)
		else:
			remove_tree(path.path_join(name))
	DirAccess.remove_absolute(path)


# What the editor's file system would say about a file: here from its first line.
func info(path: String, modified: int = -1) -> Dictionary:
	var head := FileAccess.open(path, FileAccess.READ).get_line()
	var type := RegEx.create_from_string("type=\"(\\w+)\"").search(head)
	var out := {"path": path, "type": type.get_string(1) if type != null else ""}
	if modified >= 0:
		out["modified"] = modified
	return out


func files_of(folder: String, out: Array[Dictionary] = []) -> Array[Dictionary]:
	for name: String in DirAccess.get_files_at(folder):
		if name.get_extension() == "tres":
			out.append(info(folder.path_join(name)))
	for name: String in DirAccess.get_directories_at(folder):
		files_of(folder.path_join(name), out)
	return out


func counting_loader(path: String) -> Resource:
	reads.append(path)
	return Index._read_file(path)


func read_all(index: Index) -> void:
	while index.has_pending():
		index.read_pending(1000000)


func paths(entries: Array) -> Array:
	return entries.map(func(entry: Index.Entry) -> String: return entry.path)


func make_files() -> void:
	remove_tree(DIR)
	DirAccess.make_dir_recursive_absolute(DIR)
	var pad := VASynthConfiguration.new()
	pad.set_meta("synth_tags", PackedStringArray(["pad", "Warm"]))
	pad.set_meta("synth_note", 48)
	ResourceSaver.save(pad, PAD)
	var mine := ResonatorSynthConfiguration.new()
	ResourceSaver.save(mine, MINE)
	# A resource that tells when it is loaded.
	write(DIR + "/spy.gd", "extends Curve\n\nfunc _init() -> void:\n\tEngine.set_meta(\"sound_browser_spy\", true)\n")
	write(OTHER, "[gd_resource type=\"Curve\" format=3]\n\n[ext_resource type=\"Script\" path=\"" + DIR
			+ "/spy.gd\" id=\"1\"]\n\n[resource]\nscript = ExtResource(\"1\")\n")
	write(BROKEN, "[gd_resource type=\"VASynthConfiguration\" format=3]\n\n[resource]\nwaveform = = 3\n")


func test_index() -> void:
	check("kinds: a configuration class is a sound", Index.kind_of("VASynthConfiguration", "") == Index.Kind.SOUND
			and Index.kind_of("ResonatorSynthConfiguration", "") == Index.Kind.SOUND, "")
	check("kinds: a recipe is a recipe, also through a script that extends it",
			Index.kind_of("Resource", "SynthSfxRecipe") == Index.Kind.RECIPE
			and Index.kind_of("Resource", "MyRecipe", {"MyRecipe": "SynthSfxRecipe", "SynthSfxRecipe": "Resource"}) == Index.Kind.RECIPE, "")
	check("kinds: nothing else is a sound", Index.kind_of("Curve", "") == -1 and Index.kind_of("ADSR", "") == -1
			and Index.kind_of("Resource", "SynthBake") == -1 and Index.kind_of("", "") == -1
			and Index.kind_of("Resource", "Loop", {"Loop": "Loop"}) == -1, "")

	make_files()
	var index := Index.new()
	index.loader = counting_loader
	reads.clear()
	var files := files_of(DIR)
	check("new sounds are found without reading them", index.sync(files) and reads.is_empty()
			and index.entries.size() == 3 and index.has_pending(), str(index.entries.keys()))
	var one := index.read_pending(0)
	check("a budget of nothing reads one file", one == 1 and reads.size() == 1 and index.has_pending(), str(reads))
	read_all(index)
	var binary := DIR + "/binary recipe.res"
	ResourceSaver.save(load(COIN).duplicate(), binary)
	var with_binary := files_of(DIR)
	with_binary.append({"path": binary, "type": "Resource"})
	check("a recipe saved as .res is a recipe", index.sync(with_binary)
			and index.entries.has(binary) and index.entries[binary].kind == Index.Kind.RECIPE, str(index.entries.keys()))
	DirAccess.remove_absolute(binary)
	index.sync(files)
	check("what is no sound is never loaded", not OTHER in reads and not Engine.has_meta("sound_browser_spy"), str(reads))
	load(OTHER)
	check("and the test would have seen it", Engine.has_meta("sound_browser_spy"), "")
	var pad: Index.Entry = index.entries[PAD]
	check("tags and note are read", pad.state == Index.State.OK and pad.tags == PackedStringArray(["pad", "Warm"])
			and pad.note == 48 and index.entries[MINE].note == 60, "%s %d" % [pad.tags, pad.note])
	check("a broken file is marked", index.entries[BROKEN].state == Index.State.BROKEN, "")
	var held := load(PAD) as VASynthConfiguration
	held.set_meta("synth_tags", PackedStringArray(["unsaved"]))
	index.invalidate(PAD)
	read_all(index)
	check("reading leaves the unsaved edits of a sound in use", held.get_meta("synth_tags") == PackedStringArray(["unsaved"])
			and load(PAD) == held, str(held.get_meta("synth_tags")))
	held = null
	check("reading gives the engine its error printing back", Engine.print_error_messages, "")

	reads.clear()
	check("an unchanged project is not read again", not index.sync(files) and not index.has_pending(), "")

	# Changed: by its time, or told so.
	pad.modified -= 10
	check("a changed file waits to be read", index.sync(files) and pad.state == Index.State.PENDING, "")
	var changed := VASynthConfiguration.new()
	changed.set_meta("synth_tags", PackedStringArray(["dark"]))
	ResourceSaver.save(changed, PAD)
	read_all(index)
	check("only the changed file is read, with what is on disk now", reads == [PAD] and pad.tags == PackedStringArray(["dark"])
			and pad.note == 60, str(reads, pad.tags))
	reads.clear()
	index.invalidate(MINE)
	index.invalidate(OTHER)
	read_all(index)
	check("a saved file is read again", reads == [MINE], str(reads))

	var moved := DIR + "/moved.tres"
	DirAccess.rename_absolute(MINE, moved)
	index.sync(files_of(DIR))
	read_all(index)
	check("a moved file leaves its old path", not index.entries.has(MINE) and index.entries.has(moved), str(index.entries.keys()))
	DirAccess.remove_absolute(moved)
	index.sync(files_of(DIR))
	check("a deleted file is dropped", index.entries.size() == 2 and not index.has_pending(), str(index.entries.keys()))
	index.invalidate(PAD)
	DirAccess.remove_absolute(PAD)
	index.sync(files_of(DIR))
	read_all(index)
	check("deleting a waiting file leaves nothing to read", index.entries.keys() == [BROKEN], str(index.entries.keys()))


func test_shipped() -> void:
	var index := Index.new()
	index.sync(files_of(ADDON))
	read_all(index)
	var presets := files_of(ADDON + "/presets")
	var recipes := files_of(ADDON + "/sfx/recipes")
	var wrong: Array[String] = []
	for file: Dictionary in presets + recipes:
		var entry: Index.Entry = index.entries.get(file["path"])
		if entry == null or entry.state != Index.State.OK or entry.tags.is_empty() or not entry.is_builtin() \
				or entry.tags != PackedStringArray(load(file["path"]).get_meta("synth_tags", [])):
			wrong.append(file["path"])
		elif (entry.kind == Index.Kind.RECIPE) != file["path"].contains("/recipes/"):
			wrong.append(file["path"])
	check("every shipped preset and recipe is found with its tags", wrong.is_empty() and presets.size() >= 26
			and recipes.size() >= 13, str(presets.size(), " ", recipes.size(), " ", wrong))
	check("a recipe has its own note", index.entries[COIN].note == 83, str(index.entries[COIN].note))

	check("search finds by name", BASS in paths(index.search("bass")), "")
	check("search needs every word, in any case", paths(index.search("STRUCK plucked harp")) == [ADDON + "/presets/struck/harp.tres"],
			str(paths(index.search("STRUCK plucked harp"))))
	# marimba has the tag, the string preset has it in its name too.
	var mallets := Array(paths(index.search("mallet")))
	mallets.sort()
	check("search finds by tag", mallets == [ADDON + "/presets/struck/mallet.tres", ADDON + "/presets/struck/marimba.tres"], str(mallets))
	check("search finds by path", paths(index.search("sfx/recipes/menu_")).size() == 3, str(paths(index.search("sfx/recipes/menu_"))))
	check("no match is empty", index.search("bass zzz").is_empty(), "")
	var pads := paths(index.search("", PackedStringArray(["synth", "pad"])))
	var tagged: Array[String] = []
	for file: Dictionary in presets + recipes:
		var tags := PackedStringArray(load(file["path"]).get_meta("synth_tags", []))
		if "synth" in tags and "pad" in tags:
			tagged.append(file["path"])
	check("every chosen tag is needed", sorted(pads) == sorted(tagged) and ADDON + "/presets/synth/pad_synth.tres" in pads
			and not BASS in pads, str(pads, " ", tagged))
	check("tags listed once, sorted", index.all_tags().count("sfx") == 1 and "plucked" in index.all_tags()
			and Array(index.all_tags()) == sorted(Array(index.all_tags())), str(index.all_tags()))

	make_files()
	index.sync(files_of(ADDON) + files_of(DIR))
	read_all(index)
	var all := index.search()
	var mine := index.search("", [], Index.Scope.MINE)
	var builtin := index.search("", [], Index.Scope.BUILTIN)
	check("built-in and mine divide the sounds", mine.size() == 3 and mine.size() + builtin.size() == all.size()
			and mine.all(func(e: Index.Entry) -> bool: return not e.is_builtin()), str(paths(mine)))
	check("your own sounds come first", paths(all.slice(0, 3)) == paths(mine), str(paths(all.slice(0, 4))))


func sorted(values: Array) -> Array:
	values.sort()
	return values


class FakeDirectory:
	var files: Array = [] # [path, type]
	var dirs: Array = []
	func get_file_count() -> int: return files.size()
	func get_file_path(i: int) -> String: return files[i][0]
	func get_file_type(i: int) -> StringName: return files[i][1]
	func get_subdir_count() -> int: return dirs.size()
	func get_subdir(i: int) -> Object: return dirs[i]


func test_listing_and_names() -> void:
	var top := FakeDirectory.new()
	var sub := FakeDirectory.new()
	sub.files = [["res://a/b.tres", &"Resource"]]
	top.files = [["res://c.tres", &"VASynthConfiguration"]]
	top.dirs = [sub]
	var listed := Index.list_directory(top)
	check("the file system is listed with its folders", listed == [
			{"path": "res://c.tres", "type": "VASynthConfiguration"},
			{"path": "res://a/b.tres", "type": "Resource"}], str(listed))

	var taken := ["res://my_bass.tres", "res://my_bass_2.tres", "res://s/x_copy.tres"]
	var exists := func(path: String) -> bool: return path in taken
	var no_dir := func(_path: String) -> bool: return false
	var dir := func(_path: String) -> bool: return true
	check("a built-in's copy is my_name, numbered past what exists",
			Index.copy_path(BASS, exists, no_dir) == "res://my_bass_3.tres", Index.copy_path(BASS, exists, no_dir))
	check("in res://sounds when there is one", Index.copy_path(BASS, exists, dir) == "res://sounds/my_bass.tres", "")
	check("your own sound's copy is beside it", Index.copy_path("res://s/x.tres", exists, dir) == "res://s/x_copy_2.tres"
			and Index.copy_path("res://s/x_copy.tres", exists, dir) == "res://s/x_copy_2.tres"
			and Index.copy_path("res://s/y_copy_7.res", exists, dir) == "res://s/y_copy.tres", "")


func test_copy() -> void:
	make_files()
	var copy_to := DIR + "/sub/my_bass.tres"
	# A sound that keeps an envelope in a file of its own.
	var envelope := ADSR.new()
	envelope.attack = 0.3
	ResourceSaver.save(envelope, DIR + "/envelope.tres")
	var source := (load(BASS) as VASynthConfiguration).duplicate(true) as VASynthConfiguration
	source.amplitude_modulation.source = load(DIR + "/envelope.tres")
	source.resource_name = "shared"
	ResourceSaver.save(source, DIR + "/shared.tres")
	var error := Index.save_copy(DIR + "/shared.tres", copy_to)
	check("a copy is saved, in a new folder", error.is_empty() and FileAccess.file_exists(copy_to), error)
	var text := FileAccess.get_file_as_string(copy_to)
	check("the copy refers to no other file", not text.contains("[ext_resource"), text.left(400))
	var original := load(DIR + "/shared.tres") as VASynthConfiguration
	var copy := ResourceLoader.load(copy_to, "", ResourceLoader.CACHE_MODE_IGNORE) as VASynthConfiguration
	check("the copy is independent", copy != null and copy.amplitude_modulation != original.amplitude_modulation
			and copy.amplitude_modulation.source != original.amplitude_modulation.source
			and copy.effect_chain != original.effect_chain
			and copy.effect_chain.get_effects()[0] != original.effect_chain.get_effects()[0]
			and is_equal_approx((copy.amplitude_modulation.source as ADSR).attack, 0.3), "")
	check("the copy's parameters are its own properties", copy.get_parameter("amplitude") == copy.amplitude_modulation, "")
	check("metadata stays, the name follows the file", copy.get_meta("synth_note") == 36
			and copy.get_meta("synth_tags") == original.get_meta("synth_tags") and copy.resource_name == "my_bass",
			copy.resource_name)

	var before := FileAccess.get_file_as_string(copy_to)
	check("an existing file is not overwritten", not Index.save_copy(BELL, copy_to).is_empty()
			and FileAccess.get_file_as_string(copy_to) == before, "")
	check("no copy into addons/", not Index.save_copy(BASS, ADDON + "/_tmp_copy.tres").is_empty()
			and not FileAccess.file_exists(ADDON + "/_tmp_copy.tres"), "")
	check("no way round that", not Index.save_copy(BASS, DIR + "/../addons/godot_synth/_tmp_copy.tres").is_empty()
			and not FileAccess.file_exists(ADDON + "/_tmp_copy.tres"), "")
	check("only resources, only inside the project", not Index.save_copy(BASS, DIR + "/x.txt").is_empty()
			and not Index.save_copy(BASS, "user://x.tres").is_empty() and not FileAccess.file_exists(DIR + "/x.txt"), "")
	check("a broken original is reported", not Index.save_copy(DIR + "/gone.tres", DIR + "/y.tres").is_empty(), "")

	check("a recipe can be copied", Index.save_copy(COIN, DIR + "/my_coin.tres").is_empty(), "")
	var recipe := ResourceLoader.load(DIR + "/my_coin.tres", "", ResourceLoader.CACHE_MODE_IGNORE) as SynthSfxRecipe
	var coin := load(COIN) as SynthSfxRecipe
	check("with its own sound and variations, and the same script", recipe != null and recipe.get_script() == coin.get_script()
			and recipe.configuration != coin.configuration and recipe.variations[0] != coin.variations[0]
			and recipe.render(7) == coin.render(7), "")


# ---- the panel ----

var edited: Array[String] = []
var copies: Array = []
var revealed: Array[String] = []
var clipped: Array[String] = []
var thumbnails: Array[String] = []
var project_files: Array[String] = []


func list_project() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for path: String in project_files:
		if FileAccess.file_exists(path):
			out.append(info(path))
	return out


func frames(count: int = 3) -> void:
	for i in count:
		await process_frame


func settle(panel: PanelScript) -> void:
	await frames()
	while panel.index.has_pending():
		await process_frame
	await frames()


func item_point(panel: PanelScript, path: String) -> Vector2:
	var i := panel.shown_paths().find(path)
	panel.list.force_update_list_size()
	return panel.list.get_global_transform() * (panel.list.get_item_rect(i).get_center()
			- Vector2(0, panel.list.get_v_scroll_bar().value))


func mouse(at: Vector2, pressed: bool, button: int = MOUSE_BUTTON_LEFT, double: bool = false) -> void:
	var event := InputEventMouseButton.new()
	event.position = at
	event.global_position = at
	event.button_index = button
	event.pressed = pressed
	event.double_click = double
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed and button == MOUSE_BUTTON_LEFT else 0
	root.push_input(event, true)


func motion(at: Vector2, held: bool) -> void:
	var event := InputEventMouseMotion.new()
	event.position = at
	event.global_position = at
	event.relative = Vector2(40, 0)
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if held else 0
	root.push_input(event, true)


func key(code: int) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code & KEY_CODE_MASK
		event.physical_keycode = event.keycode
		event.shift_pressed = code & KEY_MASK_SHIFT
		event.ctrl_pressed = code & KEY_MASK_CTRL
		event.pressed = pressed
		root.push_input(event, true)


# Until no note waits for a player to fade out.
func started(panel: PanelScript) -> void:
	await frames(1)
	var until := Time.get_ticks_msec() + 3000
	while panel.get_player().is_waiting() and Time.get_ticks_msec() < until:
		await process_frame
	await frames(1)


# The configuration the panel plays now, or null.
func sounding(panel: PanelScript) -> SynthConfiguration:
	var audition := panel.get_player().get_audition()
	return audition.get_configuration() if audition.get_player().is_playing() else null


func test_panel() -> void:
	make_files()
	root.size = Vector2i(500, 700)
	var panel: PanelScript = PanelScript.new()
	panel.lister = list_project
	panel.thumbnailer = func(entry: Index.Entry, _resource: Resource) -> void: thumbnails.append(entry.path)
	panel.clipboard = func(text: String) -> void: clipped.append(text)
	panel.edit_requested.connect(func(path: String) -> void: edited.append(path))
	panel.copy_requested.connect(func(source: String, proposed: String) -> void: copies.append([source, proposed]))
	panel.reveal_requested.connect(func(path: String) -> void: revealed.append(path))
	panel.size = Vector2(400, 600)
	panel.visible = false
	root.add_child(panel)
	project_files = []
	await frames()
	panel.visible = true
	await settle(panel)
	check("an empty project says what to do", panel.hint.visible and panel.hint.text.contains("Create a"), panel.hint.text)

	panel.visible = false
	project_files = [BASS, BELL, COIN, PAD, BROKEN, OTHER]
	panel.files_changed()
	await frames()
	check("nothing is read while the dock is hidden", panel.index.entries.is_empty(), "")
	panel.visible = true
	await settle(panel)
	check("the sounds are listed, your own first", Array(panel.shown_paths()) == [BROKEN, PAD, BELL, BASS, COIN],
			str(panel.shown_paths()))
	check("thumbnails are asked for the good ones", sorted(thumbnails.duplicate()) == sorted([BASS, BELL, COIN, PAD]), str(thumbnails))
	var coin_item := panel.shown_paths().find(COIN)
	check("a recipe is told apart, a broken file says so", panel.list.get_item_text(coin_item).contains("recipe")
			and panel.list.get_item_text(panel.shown_paths().find(BROKEN)).contains("broken")
			and not panel.list.get_item_text(panel.shown_paths().find(BASS)).contains("recipe"), panel.list.get_item_text(coin_item))
	panel.set_thumbnail(BASS, ImageTexture.create_from_image(Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)))
	panel.refresh()
	check("a thumbnail stays over a rebuild", panel.list.get_item_icon(panel.shown_paths().find(BASS)) != null, "")

	panel.search.text = "struck bell"
	panel.search.text_changed.emit(panel.search.text)
	check("typing filters the list", Array(panel.shown_paths()) == [BELL], str(panel.shown_paths()))
	panel.search.text = "nothing like it"
	panel.search.text_changed.emit(panel.search.text)
	check("no match says so", panel.hint.visible and panel.hint.text.contains("No sound matches"), panel.hint.text)
	panel.search.text = ""
	panel.scope_button.select(Index.Scope.MINE)
	panel.scope_button.item_selected.emit(Index.Scope.MINE)
	check("Mine shows your own", Array(panel.shown_paths()) == [BROKEN, PAD], str(panel.shown_paths()))
	panel.scope_button.select(Index.Scope.ALL)
	panel.scope_button.item_selected.emit(Index.Scope.ALL)
	panel.tag_button.about_to_popup.emit()
	var popup := panel.tag_button.get_popup()
	var tags := range(popup.item_count).map(func(i: int) -> String: return popup.get_item_text(i))
	check("the tag menu has the tags there are", "bass" in tags and "pickup" in tags and "Warm" in tags, str(tags))
	popup.index_pressed.emit(tags.find("bass"))
	check("a checked tag filters", Array(panel.shown_paths()) == [BASS] and panel.tag_button.text == "Tags (1)", str(panel.shown_paths()))
	var state := panel.get_view_state()
	popup.index_pressed.emit(tags.find("bass"))
	check("unchecking it shows all again", panel.shown_paths().size() == 5, str(panel.shown_paths()))
	panel.set_view_state(state)
	check("search and filters can be restored", Array(panel.shown_paths()) == [BASS], str(state))
	panel.select(PAD)
	check("choosing a hidden sound clears what hides it", panel.selected_path() == PAD and panel.shown_paths().size() == 5, str(panel.shown_paths()))
	await frames()

	# A click plays, on release.
	var audition := panel.get_player().get_audition()
	mouse(item_point(panel, BASS), true)
	await frames(1)
	check("pressing does not play yet", sounding(panel) == null, "")
	mouse(item_point(panel, BASS), false)
	await started(panel)
	audition = panel.get_player().get_audition()
	check("a click plays the sound at its note", sounding(panel) == load(BASS) and audition.last_note == 36
			and audition.lit_notes() == [36], str(audition.lit_notes()))
	mouse(item_point(panel, BELL), true)
	mouse(item_point(panel, BELL), false)
	await started(panel)
	audition = panel.get_player().get_audition()
	check("the next click ends the one before", sounding(panel) == load(BELL) and audition.lit_notes() == [72], str(audition.lit_notes()))
	mouse(item_point(panel, COIN), true)
	mouse(item_point(panel, COIN), false)
	await frames()
	var shot := panel.get_player().get_shot_player()
	check("a recipe plays a shot, alone", shot.playing and shot.stream is AudioStreamWAV and sounding(panel) == null, "")
	panel.list.grab_focus()
	panel.select(BASS)
	key(KEY_SPACE)
	await started(panel)
	audition = panel.get_player().get_audition()
	check("Space plays, and ends the shot", sounding(panel) == load(BASS) and not shot.playing, "")
	panel.stop()
	check("Stop silences", sounding(panel) == null and audition.get_configuration() == null, "")
	key(KEY_ENTER)
	await started(panel)
	check("Enter plays", sounding(panel) == load(BASS) and edited.is_empty(), str(edited))
	key(KEY_ESCAPE)
	check("Escape stops", sounding(panel) == null, "")
	key(KEY_DOWN)
	check("the arrows choose without playing", panel.selected_path() == COIN and sounding(panel) == null and not shot.playing, panel.selected_path())

	panel.select(BASS)
	panel.play_selected()
	await started(panel)
	panel.get_player()._process(5.0)
	check("a sound is not cut while it may still ring", sounding(panel) != null, "")
	panel.get_player()._process(60.0)
	check("one that never ends is cut in the end", sounding(panel) == null, "")
	panel.play_selected()
	await started(panel)
	panel.visible = false
	check("hiding the dock stops the sound", sounding(panel) == null, "")
	panel.visible = true
	await settle(panel)
	panel.select(BROKEN)
	check("a broken file is not played, edited or copied", not panel.play_selected() and panel.edit_button.disabled
			and panel.copy_button.disabled and panel.status.visible, panel.status.text)

	var silent := DIR + "/silent.tres"
	ResourceSaver.save(SynthSfxRecipe.new(), silent)
	project_files.append(silent)
	panel.files_changed()
	await settle(panel)
	panel.select(silent)
	check("a recipe without a sound says so", not panel.play_selected() and panel.status.text.contains("nothing to play"),
			panel.status.text)
	project_files.erase(silent)
	panel.files_changed()
	await settle(panel)

	# Edit and copy.
	panel.select(PAD)
	await frames()
	mouse(item_point(panel, PAD), true)
	mouse(item_point(panel, PAD), false)
	mouse(item_point(panel, PAD), true, MOUSE_BUTTON_LEFT, true)
	mouse(item_point(panel, PAD), false)
	await frames()
	check("a double click edits your own sound", edited == [PAD], str(edited))
	edited.clear()
	panel.list.grab_focus()
	key(KEY_MASK_SHIFT | KEY_ENTER)
	check("so does Shift+Enter", edited == [PAD], str(edited))
	edited.clear()
	panel.select(BASS)
	panel.edit_button.pressed.emit()
	check("a built-in one asks first", edited.is_empty() and panel.builtin_dialog.visible
			and panel.builtin_dialog.dialog_text.contains("overwrites"), str(edited))
	panel.builtin_dialog.custom_action.emit(&"edit")
	check("and can be edited all the same", edited == [BASS] and not panel.builtin_dialog.visible, str(edited))
	panel.edit_button.pressed.emit()
	panel.builtin_dialog.get_ok_button().pressed.emit()
	check("or copied instead", copies.size() == 1 and copies[0][0] == BASS and copies[0][1].get_file().begins_with("my_bass"), str(copies))
	copies.clear()
	panel.list.grab_focus()
	key(KEY_MASK_CTRL | KEY_D)
	check("Ctrl+D asks for a copy", copies.size() == 1 and copies[0][0] == BASS, str(copies))

	# The menu.
	panel.stop()
	mouse(item_point(panel, BELL), true, MOUSE_BUTTON_RIGHT)
	mouse(item_point(panel, BELL), false, MOUSE_BUTTON_RIGHT)
	await frames()
	check("a right click opens the menu on that sound, silently", panel.menu.visible and panel.selected_path() == BELL
			and sounding(panel) == null, panel.selected_path())
	panel.menu.hide()
	panel.menu.id_pressed.emit(PanelScript.Menu.COPY_PATH)
	panel.menu.id_pressed.emit(PanelScript.Menu.REVEAL)
	check("copy path and show in FileSystem", clipped == [BELL] and revealed == [BELL], str(clipped, revealed))
	panel.list.grab_focus()
	key(KEY_MASK_SHIFT | KEY_F10)
	check("the menu opens from the keyboard", panel.menu.visible, "")
	panel.menu.hide()

	# Dragging.
	var from := item_point(panel, BELL)
	mouse(from, true)
	motion(from + Vector2(40, 2), true)
	motion(from + Vector2(80, 2), true)
	var data: Variant = root.gui_get_drag_data()
	check("dragging gives the files data of the FileSystem dock", data is Dictionary and data["type"] == "files"
			and data["files"] == PackedStringArray([BELL]), str(data))
	mouse(from + Vector2(80, 2), false)
	await frames()
	check("a drag plays nothing", sounding(panel) == null, "")

	await test_rebuild(panel)
	await test_narrow(panel)

	# Keyboard from the search field.
	panel.search.grab_focus()
	panel.list.deselect_all()
	key(KEY_DOWN)
	check("Down goes from the search to the list", root.gui_get_focus_owner() == panel.list and panel.list.is_anything_selected(), "")
	panel.search.grab_focus()
	panel.search.text_submitted.emit("")
	check("Enter in the search plays", sounding(panel) != null or panel.get_player().get_shot_player().playing
			or panel.selected_path() == BROKEN, panel.selected_path())
	panel.stop()

	# A copy shows up, chosen, and a removed file goes.
	var destination := DIR + "/zz_copy.tres"
	panel.search.text = "bell"
	panel.search.text_changed.emit("bell")
	project_files.append(destination)
	check("make_copy saves", panel.make_copy(BELL, destination).is_empty(), panel.status.text)
	await settle(panel)
	check("the copy is listed and chosen, the search out of the way", panel.selected_path() == destination and panel.search.text == "",
			str(panel.selected_path(), " ", panel.shown_paths()))
	check("a refused copy says why", not panel.make_copy(BELL, destination).is_empty() and panel.status.text.contains("exists"), panel.status.text)
	DirAccess.remove_absolute(destination)
	panel.files_changed()
	await settle(panel)
	check("a deleted file leaves the list", not destination in panel.shown_paths(), str(panel.shown_paths()))

	panel.free()
	await frames()
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	var second: PanelScript = PanelScript.new()
	second.lister = list_project
	root.add_child(second)
	await settle(second)
	second.select(BASS)
	second.play_selected()
	await frames()
	second.free()
	await frames()
	check("the panel is freed with all its nodes", int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)) == nodes
			and int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) == 0,
			"%d %d" % [Performance.get_monitor(Performance.OBJECT_NODE_COUNT), Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)])


# The list is rebuilt while files are read: a click and the view survive it.
func test_rebuild(panel: PanelScript) -> void:
	panel.stop()
	await frames()
	panel.size = Vector2(400, 260)
	await frames()
	panel.select(BELL)
	panel.list.grab_focus()
	panel.list.force_update_list_size()
	var bar := panel.list.get_v_scroll_bar()
	bar.value = bar.max_value
	var scroll := bar.value
	var shot := panel.get_player().get_shot_player()
	var at := item_point(panel, BASS)
	mouse(at, true)
	panel.refresh()
	mouse(at, false)
	await started(panel)
	check("a click survives a rebuild of the list", sounding(panel) == load(BASS), str(sounding(panel)))
	panel.refresh()
	check("so do selection, scroll position and focus", scroll > 0 and is_equal_approx(bar.value, scroll)
			and panel.selected_path() == BASS and root.gui_get_focus_owner() == panel.list,
			str(scroll, " ", bar.value, " ", panel.selected_path()))
	key(KEY_DOWN)
	check("and the arrows go on from there", panel.selected_path() == COIN, panel.selected_path())
	panel.stop()
	shot.stop()
	panel.size = Vector2(400, 600)
	await frames()


func test_narrow(panel: PanelScript) -> void:
	var theme := Theme.new()
	var icon := ImageTexture.create_from_image(Image.create_empty(16, 16, false, Image.FORMAT_RGBA8))
	for name: String in ["Edit", "Duplicate", "Stop"]:
		theme.set_icon(name, "EditorIcons", icon)
	panel.theme = theme
	panel.size = Vector2(180, 600)
	await frames()
	var buttons: Array[Button] = [panel.edit_button, panel.copy_button, panel.stop_button]
	check("a narrow dock keeps the buttons in one row", buttons.all(func(b: Button) -> bool:
		return b.text.is_empty() and b.position.y == buttons[0].position.y and not b.tooltip_text.is_empty()),
			str(buttons.map(func(b: Button) -> Array: return [b.text, b.position])))
	panel.size = Vector2(400, 600)
	await frames()
	check("a wide one has their texts", panel.copy_button.text == "Make a copy..." and panel.edit_button.text == "Edit",
			panel.copy_button.text)
	panel.theme = null


# ---- what is heard ----

var capture := AudioEffectCapture.new()


func wait(seconds: float) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < until:
		await process_frame


# The largest step between neighbouring samples of what was heard since the last
# clear_buffer(), and the loudest sample.
func heard() -> Vector2:
	var samples := capture.get_buffer(capture.get_frames_available())
	var out := Vector2.ZERO
	for i in range(1, samples.size()):
		out.x = maxf(out.x, absf(samples[i].x - samples[i - 1].x))
		out.y = maxf(out.y, absf(samples[i].x))
	return out


func sine(attack: float) -> VASynthConfiguration:
	var envelope := ADSR.new()
	envelope.attack = attack
	envelope.decay = 2.0
	envelope.sustain_level = 0.9
	envelope.release = 0.3
	var config := VASynthConfiguration.new()
	config.bottom_waveform = 0
	config.middle_waveform = 0
	config.top_waveform = 0
	config.amplitude_modulation.source = envelope
	config.amplitude_modulation.mod_type = 2
	config.amplitude_modulation.mod_amount = 1.0
	config.set_meta("synth_note", 45)
	return config


func test_switching() -> void:
	capture.buffer_length = 2.0
	AudioServer.add_bus_effect(0, capture)
	var player: PlayerScript = PlayerScript.new()
	root.add_child(player)
	var first := sine(0.02)
	var second := sine(0.03)
	await wait(0.2)

	capture.clear_buffer()
	player.play(first)
	await wait(0.4)
	capture.clear_buffer()
	await wait(0.2)
	var plain := heard()
	var limit := plain.x * 3.0
	check("the capture hears the sound", plain.y > 0.05 and plain.x < 0.03, str(plain))
	player.play(second)
	check("the next sound does not wait for the one before to fade", not player.is_waiting()
			and player.get_audition().get_configuration() == second, "")
	await wait(0.3)

	for switch: Array in [["another sound", second], ["the same sound again", second]]:
		var worst := 0.0
		for i in 4:
			capture.clear_buffer()
			await wait(0.05)
			player.play(switch[1])
			await wait(0.25)
			worst = maxf(worst, heard().x)
		check("no click going to " + switch[0], worst < limit, "%f against %f" % [worst, plain.x])

	# Clicks faster than the players can fade.
	var worst_quick := 0.0
	for gap: float in [0.0, 0.004, 0.012, 0.03]:
		capture.clear_buffer()
		await wait(0.05)
		for sound: VASynthConfiguration in [first, second, first, second, first]:
			player.play(sound)
			await wait(gap)
		await wait(0.3)
		worst_quick = maxf(worst_quick, heard().x)
	check("no click from quick clicks", worst_quick < limit, "%f against %f" % [worst_quick, plain.x])
	var playing := player.get_auditions().filter(func(a: Object) -> bool: return a.get_configuration() != null)
	check("the last of them is what sounds, alone", not player.is_waiting() and playing.size() == 1
			and player.get_audition().get_configuration() == first, str(playing.size()))

	player.play(second)
	player.play(first)
	player.stop()
	await wait(0.2)
	capture.clear_buffer()
	await wait(0.3)
	check("stop leaves nothing waiting or hanging", not player.is_waiting() and heard().y < 0.001, "")
	player.free()
	AudioServer.remove_bus_effect(0, AudioServer.get_bus_effect_count(0) - 1)


# ---- in the editor ----

const PROBE := """@tool
extends EditorPlugin

func _enter_tree() -> void:
	_run.call_deferred()

func _say(name: String, ok: bool, detail: String = "") -> void:
	print("PROBE %s %s %s" % ["PASS" if ok else "FAIL", name, "" if ok else detail])

func _wait(done: Callable) -> bool:
	for i in 1200:
		if done.call():
			return true
		await get_tree().process_frame
	return false

func _run() -> void:
	var files := EditorInterface.get_resource_filesystem()
	await _wait(func() -> bool: return not files.is_scanning())
	for i in 30:
		await get_tree().process_frame
	var found := EditorInterface.get_base_control().find_children("*", "EditorDock", true, false).filter(
			func(dock: Node) -> bool: return dock.title == "Sounds")
	_say("the plugin adds the Sounds dock", found.size() == 1, str(found.size()))
	if found.size() != 1:
		get_tree().quit()
		return
	var dock: EditorDock = found[0]
	var panel = dock.panel
	_say("nothing is read before the dock is shown", panel.index.entries.is_empty(), str(panel.index.entries.size()))
	dock.make_visible()
	await _wait(func() -> bool: return panel.index.entries.size() > 30 and not panel.index.has_pending())
	var coin := "res://addons/godot_synth/sfx/recipes/coin.tres"
	var bass := "res://addons/godot_synth/presets/synth/bass.tres"
	_say("presets and recipes are found by type", panel.index.entries.has(coin) and panel.index.entries.has(bass)
			and "pickup" in panel.index.entries[coin].tags and "bass" in panel.index.entries[bass].tags,
			str(panel.index.entries.size()))
	_say("a script that extends the recipe is one too", panel.index.entries.has("res://own_recipe.tres"), str(panel.index.entries.keys().filter(func(p: String) -> bool: return not p.begins_with("res://addons"))))
	_say("what is no sound is not loaded", not panel.index.entries.has("res://curve.tres") and not ResourceLoader.has_cached("res://curve.tres"), "")

	var made := VASynthConfiguration.new()
	made.set_meta("synth_tags", PackedStringArray(["fresh"]))
	ResourceSaver.save(made, "res://made.tres")
	files.update_file("res://made.tres")
	var listed := await _wait(func() -> bool: return "res://made.tres" in panel.shown_paths())
	await _wait(func() -> bool: return not panel.index.has_pending())
	_say("a new file is listed", listed and "fresh" in panel.index.entries["res://made.tres"].tags)
	made.set_meta("synth_tags", PackedStringArray(["edited"]))
	ResourceSaver.save(made, "res://made.tres")
	made.take_over_path("res://made.tres")
	var plugin: Node = get_parent().get_children().filter(func(node: Node) -> bool: return "sound_browser" in node)[0]
	plugin._on_resource_saved(made)
	files.update_file("res://made.tres")
	var again := await _wait(func() -> bool: return panel.index.entries["res://made.tres"].tags == PackedStringArray(["edited"]))
	_say("a saved file is read again", again, str(panel.index.entries["res://made.tres"].tags))

	panel.select(bass)
	panel.play_selected()
	var was_playing: bool = panel.get_player().get_audition().get_configuration() != null
	plugin._build()
	_say("running the project stops the sound", was_playing and panel.get_player().get_audition().get_configuration() == null)
	panel.copy_requested.emit(bass, "res://my_bass.tres")
	_say("a copy asks for a place", dock.copy_dialog.visible and dock.copy_dialog.current_path == "res://my_bass.tres",
			dock.copy_dialog.current_path)
	dock.copy_dialog.hide()
	panel.reveal_requested.emit(bass)
	for i in 5:
		await get_tree().process_frame
	_say("show in FileSystem goes to the file", EditorInterface.get_current_path() == bass, EditorInterface.get_current_path())

	# The FileSystem dock shares the tabs: come back.
	dock.make_visible()
	# The other ways a change is told: each has to lead to another read.
	var entry = panel.index.entries[bass]
	entry.tags = PackedStringArray(["stale"])
	files.resources_reload.emit(PackedStringArray([bass]))
	_say("a reloaded resource is read again", await _wait(func() -> bool: return "bass" in entry.tags))
	for told: Signal in [files.sources_changed, files.filesystem_changed]:
		entry.tags = PackedStringArray(["stale"])
		entry.modified -= 10
		if told == files.sources_changed:
			told.emit(false)
		else:
			told.emit()
		_say("a change told by %s is looked for" % told.get_name(), await _wait(func() -> bool: return "bass" in entry.tags))

	var recipe := (load(coin) as SynthSfxRecipe).duplicate(true) as SynthSfxRecipe
	dock._request_thumbnail(panel.index.entries[coin], recipe)
	_say("a recipe's thumbnail leaves its sound alone", not recipe.configuration.has_meta("synth_note"))
	var picture := ImageTexture.create_from_image(Image.create_empty(8, 8, false, Image.FORMAT_RGBA8))
	dock._on_preview("", picture, picture, bass)
	_say("a thumbnail reaches the list", panel.list.get_item_icon(panel.shown_paths().find(bass)) == picture)

	dock._copy_source = bass
	dock._on_copy_chosen("res://curve.tres")
	await get_tree().process_frame
	var alerts := get_tree().root.find_children("*", "AcceptDialog", true, false).filter(
			func(node: Node) -> bool: return node.title == "No copy made")
	_say("a refused copy says so in a dialog", alerts.size() == 1 and alerts[0].visible and "exists" in alerts[0].dialog_text,
			str(alerts.size()))
	for alert: Node in alerts:
		alert.free()

	var target := "res://own/my_bass.tres"
	dock._copy_source = bass
	dock._on_copy_chosen(target)
	var chosen := await _wait(func() -> bool: return panel.selected_path() == target)
	await _wait(func() -> bool: return EditorInterface.get_inspector().get_edited_object() != null)
	var edited := EditorInterface.get_inspector().get_edited_object() as Resource
	_say("a copy is chosen and opened in the inspector", chosen and edited != null and edited.resource_path == target,
			"%s %s" % [panel.selected_path(), edited.resource_path if edited != null else "nothing"])

	DirAccess.remove_absolute("res://made.tres")
	files.update_file("res://made.tres")
	_say("a removed file leaves the list", await _wait(func() -> bool: return not "res://made.tres" in panel.shown_paths()))

	panel.search.text = "kept words"
	panel.search.text_changed.emit("kept words")
	var stored: Dictionary = EditorInterface.get_editor_settings().get_project_metadata("godot_synth_sounds", "view", {})
	_say("the search is kept for the project", stored.get("search") == "kept words", str(stored))

	EditorInterface.set_plugin_enabled("res://addons/godot_synth/plugin.cfg", false)
	for i in 5:
		await get_tree().process_frame
	_say("disabling the plugin removes the dock", not is_instance_valid(dock))
	EditorInterface.set_plugin_enabled("res://addons/godot_synth/plugin.cfg", true)
	for i in 5:
		await get_tree().process_frame
	found = EditorInterface.get_base_control().find_children("*", "EditorDock", true, false).filter(
			func(node: Node) -> bool: return node.title == "Sounds")
	_say("enabling it again restores the dock and the search", found.size() == 1 and found[0].panel.search.text == "kept words")
	print("PROBE DONE")
	get_tree().quit()
"""


func copy_tree(from: String, to: String) -> void:
	DirAccess.make_dir_recursive_absolute(to)
	for name: String in DirAccess.get_files_at(from):
		DirAccess.copy_absolute(from.path_join(name), to.path_join(name))
	for name: String in DirAccess.get_directories_at(from):
		copy_tree(from.path_join(name), to.path_join(name))


func test_editor() -> void:
	remove_tree(EDITOR_DIR)
	var project := EDITOR_DIR.path_join("project")
	copy_tree(ADDON, project.path_join("addons/godot_synth"))
	DirAccess.make_dir_recursive_absolute(project.path_join("addons/probe"))
	write(project.path_join("addons/probe/plugin.cfg"), "[plugin]\nname=\"probe\"\ndescription=\"\"\nauthor=\"\"\nversion=\"1\"\nscript=\"probe.gd\"\n")
	write(project.path_join("addons/probe/probe.gd"), PROBE)
	write(project.path_join("project.godot"), "config_version=5\n\n[editor_plugins]\n\nenabled=PackedStringArray(\"res://addons/godot_synth/plugin.cfg\")\n")
	ResourceSaver.save(Curve.new(), project.path_join("curve.tres"))
	write(project.path_join("own_recipe.gd"), "@tool\nclass_name OwnRecipe\nextends SynthSfxRecipe\n")
	write(project.path_join("own_recipe.tres"), "[gd_resource type=\"Resource\" script_class=\"OwnRecipe\" format=3]\n\n"
			+ "[ext_resource type=\"Script\" path=\"res://own_recipe.gd\" id=\"1\"]\n\n[resource]\nscript = ExtResource(\"1\")\n")
	var at := ProjectSettings.globalize_path(project)
	var output: Array = []
	OS.execute(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy", "--path", at, "--import"], output, true)
	write(project.path_join("project.godot"), "config_version=5\n\n[editor_plugins]\n\nenabled=PackedStringArray(\"res://addons/godot_synth/plugin.cfg\", \"res://addons/probe/plugin.cfg\")\n")
	output.clear()
	OS.execute(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy", "--path", at, "--editor", "--quit-after", "20000"], output, true)
	var text := str(output[0])
	for line: String in text.split("\n"):
		if line.begins_with("PROBE PASS ") or line.begins_with("PROBE FAIL "):
			var rest := line.substr(11)
			check("editor: " + rest.strip_edges(), line.begins_with("PROBE PASS "), "see above")
	check("the editor run finished", text.contains("PROBE DONE"), text.right(3000))
	var errors := Array(text.split("\n")).filter(func(line: String) -> bool:
		return line.begins_with("SCRIPT ERROR") or line.begins_with("ERROR:"))
	check("without script errors", errors.is_empty(), str(errors))
	remove_tree(EDITOR_DIR)


func _initialize() -> void:
	test_index()
	test_shipped()
	test_listing_and_names()
	test_copy()
	await test_panel()
	await test_switching()
	test_editor()
	remove_tree(DIR)
	print("%d failures" % failures.size())
	quit(1 if not failures.is_empty() else 0)
