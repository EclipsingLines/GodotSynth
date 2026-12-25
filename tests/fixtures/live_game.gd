extends SceneTree
# The game of test_live_editing.gd's debugger check: one AudioSynthPlayer and no script of the
# addon. Writes "ready", then the amplitude once a message has changed it.

var _config: SynthConfiguration
var _result := ""
var _start := 0.0
var _frames := 0

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	_result = args[1]
	_config = load(args[0])
	_start = _config.get_parameter("amplitude").base_value
	var player := AudioSynthPlayer.new()
	player.configuration = _config
	root.add_child.call_deferred(player)

func _process(_delta: float) -> bool:
	_frames += 1
	var value: float = _config.get_parameter("amplitude").base_value
	if _frames == 3:
		_write("ready")
	if value != _start:
		_write(str(value))
		return _quit()
	return _quit() if _frames > 2000 else false

func _quit() -> bool:
	for child: Node in root.get_children():
		child.free()
	return true

func _write(text: String) -> void:
	var file := FileAccess.open(_result, FileAccess.WRITE)
	file.store_string(text)
