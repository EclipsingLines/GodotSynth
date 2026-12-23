@tool
extends RefCounted
## Runs CueChecker on a WorkerThreadPool task, so that typing never waits for it.
## One task runs at a time. A request made meanwhile replaces the waiting one,
## and the result of a replaced text is thrown away.
##
## The owner calls poll() each frame while is_busy(), and stop() before it goes.

signal finished(diagnostics: Array)

const CheckerScript = preload("res://addons/godot_synth/cue/cue_checker.gd")

var _catalog: Dictionary
var _task: int = -1
var _box: Dictionary = {}   # written by the task, read after it has completed
var _waiting: bool = false
var _text: String = ""


func _init(catalog: Dictionary) -> void:
	_catalog = catalog


## For the next request. A running task keeps the one it was started with.
func set_catalog(catalog: Dictionary) -> void:
	_catalog = catalog


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)


func request(text: String) -> void:
	_text = text
	_waiting = true
	if _task == -1:
		_start()


func is_busy() -> bool:
	return _task != -1


func poll() -> void:
	if _task == -1 or not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	if _waiting:
		_start()   # the finished result is of an older text
		return
	finished.emit(_box["diagnostics"])


## Forgets the waiting text and waits for the running task.
func stop() -> void:
	_waiting = false
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _start() -> void:
	_waiting = false
	_box = {}
	_task = WorkerThreadPool.add_task(_check.bind(_text, _catalog, _box), false, "Check cue text")


static func _check(text: String, catalog: Dictionary, box: Dictionary) -> void:
	box["diagnostics"] = CheckerScript.check_source(text, "", catalog)["diagnostics"]
