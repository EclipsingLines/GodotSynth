extends SceneTree
# Renews tests/fixtures/sound_fingerprints.json, the fingerprints of every shipped sound, and prints
# what changed against the committed ones. tests/test_sound_fingerprints.gd checks them.
# Run: godot --headless --audio-driver Dummy --path project -s ../tools/sound_fingerprints.gd -- [options] [names]
#   names          only sounds whose name contains one of these, such as preset/synth or sfx/coin
#   --check        write no fingerprints, only print what changed
#   --wav FOLDER   also write the sounds as WAV files into FOLDER, to listen to them. For before and
#                  after, run it with another folder on a checkout without your change.

const Prints = preload("res://../tests/fixtures/sound_fingerprint.gd")


func _initialize() -> void:
	var only: Array[String] = []
	var check := false
	var folder := ""
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		if args[i] == "--check":
			check = true
		elif args[i] == "--wav" and i + 1 < args.size():
			i += 1
			folder = args[i]
		elif args[i].begins_with("--"):
			printerr("unknown option or missing folder: " + args[i])
			quit(2)
			return
		else:
			only.append(args[i])
		i += 1
	if not folder.is_empty() and DirAccess.make_dir_recursive_absolute(folder) != OK:
		printerr("cannot make the folder " + folder)
		quit(2)
		return

	var sounds: Dictionary = Prints.sounds()
	var chosen: Array = sounds.keys().filter(func(name: String) -> bool:
		return only.is_empty() or only.any(func(part: String) -> bool: return name.contains(part)))
	if chosen.is_empty():
		printerr("no sound has such a name")
		quit(2)
		return
	var stored: Dictionary = Prints.read()
	# Writing over a file that cannot be read would lose every line that is not rendered now.
	if stored.is_empty() and FileAccess.file_exists(Prints.FILE):
		printerr("cannot read %s: mend it, or delete it to take all fingerprints anew" % Prints.FILE)
		quit(1)
		return
	var prints := stored.duplicate()
	var changed := 0
	for name: String in chosen:
		var info := {}
		var frames: PackedVector2Array = Prints.render(sounds[name], info)
		if frames.is_empty():
			printerr("%s: nothing was rendered" % name)
			quit(1)
			return
		var now: Dictionary = Prints.rounded(Prints.measure(frames))
		now.merge(info)
		# A second render differs only where noise cannot be seeded.
		if Prints.render(sounds[name]) != frames:
			now.noisy = true
		if not folder.is_empty():
			var path := folder.path_join(name.replace("/", "_") + ".wav")
			if SynthSfxRecipe.to_wav(frames, true, Prints.SR).save_to_wav(path) != OK:
				printerr("cannot write " + path)
				quit(1)
				return
		if not stored.has(name):
			print("new: " + name)
			changed += 1
		else:
			var differences: PackedStringArray = Prints.compare(stored[name], now)
			if not differences.is_empty():
				print("%s: %s" % [name, "; ".join(differences)])
				changed += 1
		prints[name] = now
	if only.is_empty():
		for name: String in stored:
			if not sounds.has(name):
				print("gone: " + name)
				prints.erase(name)
				changed += 1
	print("%d sounds rendered, %d changed" % [chosen.size(), changed])
	if not check:
		if not Prints.write(prints):
			printerr("cannot write " + Prints.FILE)
			quit(1)
			return
		print("written: " + ProjectSettings.globalize_path(Prints.FILE).simplify_path())
	quit(0)
