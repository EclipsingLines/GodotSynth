@tool
extends Node
## Runs the views' render jobs on the worker pool, one at a time. It outlives the
## inspector's controls, so a view can be freed while its job runs.

var _queue: Array[Dictionary] = []
var _running := {}
var _task := -1


## Queues job for owner_id, in place of the owner's older one. `done` is called
## on the main thread with the job, unless its owner is gone by then.
func submit(owner_id: int, job: RefCounted, done: Callable) -> void:
	cancel(owner_id)
	_queue.append({"owner": owner_id, "job": job, "done": done})
	_start()


func cancel(owner_id: int) -> void:
	_queue = _queue.filter(func(entry: Dictionary) -> bool: return entry.owner != owner_id)
	if not _running.is_empty() and _running.owner == owner_id:
		_running.job.cancelled = true


func is_busy() -> bool:
	return _task != -1 or not _queue.is_empty()


func _process(_delta: float) -> void:
	if _task != -1 and WorkerThreadPool.is_task_completed(_task):
		var finished := _running
		_finish()
		var done: Callable = finished.done
		if not finished.job.cancelled and done.is_valid():
			done.call(finished.job)
	_start()


func _start() -> void:
	if _task != -1 or _queue.is_empty() or not is_inside_tree():
		return
	_running = _queue.pop_front()
	_task = WorkerThreadPool.add_task(Callable(_running.job, "run"), false, "Synth sound view")


func _finish() -> void:
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	_running = {}


# The plugin is disabled or the editor quits: a task must not outlive us. A
# cancelled job stops after the step it is in.
func _exit_tree() -> void:
	_queue.clear()
	if _task != -1:
		_running.job.cancelled = true
		_finish()
