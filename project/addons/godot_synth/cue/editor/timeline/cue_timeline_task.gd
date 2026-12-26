extends RefCounted
## One slow piece of work at a time on the WorkerThreadPool, for the timeline. A new request
## replaces the waiting one and cancels the running one, whose result is thrown away.
##
## The owner calls poll() each frame while is_busy(), and stop() before it goes.

signal finished(job: Job)


class Job:
	## Set from the main thread; the work looks at it between its steps.
	var cancelled: bool = false

	func cancel() -> void:
		cancelled = true

	func is_cancelled() -> bool:
		return cancelled

	func run() -> void:
		pass


class Render:
	extends Job
	const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")
	const CatalogScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_catalog.gd")
	const ModelScript = preload("res://addons/godot_synth/cue/editor/timeline/cue_timeline_model.gd")
	## Frames turned into the WAV between two looks at `cancelled`.
	const CHUNK := 1 << 16

	var source: String
	var scenario: Dictionary
	var catalog: CatalogScript
	var instruments: Dictionary   # as ModelScript.build() takes them
	var result: Dictionary
	var model: Dictionary
	var wav: AudioStreamWAV

	func run() -> void:
		if cancelled:
			return
		result = RendererScript.render(source, scenario, catalog, is_cancelled, {"sources": true})
		if cancelled or not result["ok"]:
			return
		model = ModelScript.build(result, instruments)
		var frames: PackedVector2Array = result["frames"]
		if frames.is_empty():
			return   # nothing to hear: no WAV
		var data := PackedByteArray()
		for from: int in range(0, frames.size(), CHUNK):
			if cancelled:
				return
			var part: AudioStreamWAV = RendererScript.to_wav(frames.slice(from, from + CHUNK), result["sample_rate"])
			data.append_array(part.data)
		wav = RendererScript.to_wav(PackedVector2Array(), result["sample_rate"])
		wav.data = data


class Export:
	extends Job
	const ReportScript = preload("res://addons/godot_synth/cue/cue_analysis_report.gd")

	var path: String
	var cue_name: String
	var wav: AudioStreamWAV
	var result: Dictionary
	var roles: Dictionary
	var error: Error = OK
	var summary: Array = []

	func run() -> void:
		error = wav.save_to_wav(path)
		if error == OK and not cancelled:
			summary = ReportScript.build(result, roles, cue_name)["summary"]


## The preview again with its stems, one file per instrument, and its mix.
class Stems:
	extends Job
	const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")

	var source: String
	var scenario: Dictionary
	var catalog: CueCatalog
	var dir: String
	var prefix: String
	## {files, silent, clipped, error} of save_stems(), {error} when the render failed.
	var saved: Dictionary = {}

	func run() -> void:
		var result := RendererScript.render(source, scenario, catalog, is_cancelled, {"stems": true})
		if cancelled:
			return
		if not result["ok"]:
			saved = {"error": "; ".join((result["diagnostics"] as Array).map(func(d: Dictionary) -> String: return d["message"]))}
			return
		# With the mix of this render: another render of the cue has other noise, so the stems
		# add up to this file only.
		saved = RendererScript.save_stems(result["stems"], result["sample_rate"], dir, prefix, false, is_cancelled, result["frames"])


class Loop:
	extends Job
	const RendererScript = preload("res://addons/godot_synth/cue/cue_renderer.gd")

	var source: String
	var options: Dictionary
	var catalog: CueCatalog
	var path: String
	var result: Dictionary = {}
	var error: String = ""

	func run() -> void:
		result = RendererScript.render_loop(source, options, catalog, is_cancelled)
		if cancelled:
			return
		if not result["ok"]:
			error = "; ".join((result["diagnostics"] as Array).map(func(d: Dictionary) -> String: return d["message"]))
		elif RendererScript.save_loop_wav(result["frames"], result["sample_rate"], path) != OK:
			error = "cannot write " + path


## Renders the parts of a baked cue; the files are written on the main thread.
class Bake:
	extends Job
	const BakeScript = preload("res://addons/godot_synth/cue/cue_bake.gd")

	var source: String
	var options: Dictionary
	var catalog: CueCatalog
	var dir: String
	var result: Dictionary = {}
	## The user's Cancel. Unlike `cancelled`, the job still reports back.
	var stopped: bool = false
	var done: int = 0
	var total: int = 0

	func run() -> void:
		result = BakeScript.render(source, catalog, options,
				func() -> bool: return cancelled or stopped,
				func(at: int, of: int) -> void:
					done = at
					total = of)


var _running: Job
var _waiting: Job
var _task: int = -1


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _task != -1:
		_running.cancel()
		WorkerThreadPool.wait_for_task_completion(_task)


func request(job: Job) -> void:
	if _task == -1:
		_start(job)
		return
	_running.cancel()
	_waiting = job


func is_busy() -> bool:
	return _task != -1


func poll() -> void:
	if _task == -1 or not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	var done := _running
	_running = null
	if _waiting != null:
		var next := _waiting
		_waiting = null
		_start(next)
	elif not done.cancelled:
		finished.emit(done)


## Forgets the waiting job and cancels the running one without waiting: poll() collects it.
func cancel() -> void:
	_waiting = null
	if _task != -1:
		_running.cancel()


## Forgets the waiting job, cancels the running one and waits for it. A render looks at the flag
## every few thousand frames, so the wait is short.
func stop() -> void:
	_waiting = null
	if _task != -1:
		_running.cancel()
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_running = null


func _start(job: Job) -> void:
	_running = job
	_task = WorkerThreadPool.add_task(job.run, false, "Cue timeline")
