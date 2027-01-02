class_name SavedInputBuffer
extends InputBuffer

## Server-side adaptive input jitter buffer.
## - Strictly orders commands by sequence number and deduplicates redundant windows.
## - Never leaves stale edge flags (jump, shoot, tackle, latch, etc.) stuck on underrun.
## - Dynamically adjusts target buffer depth under jitter and catches up on bursts
##   so latency never accumulates over time.

const MIN_TARGET_DEPTH: int = 1
const DEFAULT_TARGET_DEPTH: int = 2
const MAX_TARGET_DEPTH: int = 5
const MAX_QUEUE_SIZE: int = 30
const HOLD_TICKS: int = 6           # ~100ms at 60Hz before decaying movement to neutral
const MAX_GAP_WAIT_TICKS: int = 2   # Wait up to 2 ticks (~33ms) for an out-of-order packet

var _queue: Array[Dictionary] = []
var _queued_sequences: Dictionary = {}
var _next_expected_seq: int = -1
var _last_input: Dictionary = {}
var _ticks_since_input: int = 0
var _gap_wait_ticks: int = 0

# Adaptive jitter tuning
var target_depth: int = DEFAULT_TARGET_DEPTH
var _underruns_window: int = 0
var _healthy_ticks: int = 0
var _primed: bool = false

# Telemetry
var underrun_count: int = 0
var dropped_old_count: int = 0
var catchup_count: int = 0

func reset() -> void:
	super.reset()
	clear()

func clear() -> void:
	_queue.clear()
	_queued_sequences.clear()
	_next_expected_seq = -1
	_last_input = {}
	_ticks_since_input = 0
	_gap_wait_ticks = 0
	target_depth = DEFAULT_TARGET_DEPTH
	_underruns_window = 0
	_healthy_ticks = 0
	_primed = false

func push_input(input: Dictionary) -> bool:
	if not input.has("seq"):
		return false
	var input_seq := int(input["seq"])
	if input_seq < 0:
		return false
	if last_processed_seq >= 0 and input_seq <= last_processed_seq:
		dropped_old_count += 1
		return false
	if _queued_sequences.has(input_seq):
		return false
	_queue.append(input.duplicate(true))
	_queued_sequences[input_seq] = true
	return true

func save_input(cmd: Array) -> void:
	push_input_batch(cmd)

func push_back(input: Dictionary) -> void:
	push_input(input)

func push_input_batch(inputs: Array) -> void:
	if inputs.is_empty():
		return

	var added := false
	for item in inputs:
		if not (item is Dictionary):
			continue
		var input: Dictionary = item
		if not input.has("seq"):
			continue
		var input_seq := int(input["seq"])
		if input_seq < 0:
			continue
		if last_processed_seq >= 0 and input_seq <= last_processed_seq:
			continue
		if _queued_sequences.has(input_seq):
			continue
		_queued_sequences[input_seq] = true
		_queue.append(input.duplicate(true))
		added = true

	if added:
		_queue.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return int(a["seq"]) < int(b["seq"])
		)
		_enforce_max_queue_size()

func _enforce_max_queue_size() -> void:
	# Only compact on extreme stalls (> MAX_QUEUE_SIZE = 500ms).
	# Merge any discrete edge flags forward so jumps/shots/tackles are not dropped.
	while _queue.size() > MAX_QUEUE_SIZE:
		var dropped: Dictionary = _queue.pop_front()
		var d_seq := int(dropped["seq"])
		_queued_sequences.erase(d_seq)
		if last_processed_seq < d_seq:
			last_processed_seq = d_seq
		if not _queue.is_empty():
			var next_cmd: Dictionary = _queue[0]
			for key in [
				"jump_pressed",
				"tackle_pressed",
				"stop_ball",
				"shoot_up",
				"latch_toggle",
				"assist_pass_pressed",
				"ability_toggle",
				"ability_action1",
				"ability_action3",
			]:
				if bool(dropped.get(key, false)):
					next_cmd[key] = true
					if key == "shoot_up" and dropped.get("aim_position") != null and next_cmd.get("aim_position") == null:
						next_cmd["aim_position"] = dropped["aim_position"]
		dropped_old_count += 1

func get_drain_count() -> int:
	if not _primed:
		return 1
	var qsize := _queue.size()
	if qsize > target_depth + 8:
		catchup_count += 2
		return 3
	if qsize > target_depth + 2:
		catchup_count += 1
		return 2
	return 1

func _make_synthetic_continuation() -> Dictionary:
	_ticks_since_input += 1
	if _last_input.is_empty() or _ticks_since_input > HOLD_TICKS:
		var neutral := {
			"mvx": 0.0,
			"mvz": 0.0,
			"move_right": 0.0,
			"move_left": 0.0,
			"move_forward": 0.0,
			"move_back": 0.0,
			"move_magnitude": 0.0,
			"sprint": false,
			"rmb": false,
			"dribble": false,
			"shoot_down": false,
			"jump_pressed": false,
			"tackle_pressed": false,
			"stop_ball": false,
			"shoot_up": false,
			"latch_toggle": false,
			"assist_pass_pressed": false,
			"ability_toggle": false,
			"ability_action1": false,
			"ability_action3": false,
			"aim_position": null,
			"synthetic": true,
		}
		if not _last_input.is_empty():
			neutral["yaw"] = float(_last_input.get("yaw", 0.0))
			neutral["pitch"] = float(_last_input.get("pitch", 0.0))
			neutral["cam_yaw"] = float(_last_input.get("cam_yaw", neutral["yaw"]))
			neutral["aim_az"] = float(_last_input.get("aim_az", 0.0))
			neutral["aim_el"] = float(_last_input.get("aim_el", 0.0))
		current_input = neutral
		return neutral

	# Repeat continuous movement axes/aim while clearing all one-shot edge triggers
	# so jumps/shots/tackles never double-fire on a packet gap.
	var cont := _last_input.duplicate(false)
	cont["jump_pressed"] = false
	cont["tackle_pressed"] = false
	cont["stop_ball"] = false
	cont["shoot_up"] = false
	cont["latch_toggle"] = false
	cont["assist_pass_pressed"] = false
	cont["ability_toggle"] = false
	cont["ability_action1"] = false
	cont["ability_action3"] = false
	cont["aim_position"] = null
	cont["synthetic"] = true
	current_input = cont
	return cont

func _record_underrun() -> void:
	underrun_count += 1
	_underruns_window += 1
	_healthy_ticks = 0
	if _underruns_window >= 2 and target_depth < MAX_TARGET_DEPTH:
		target_depth += 1
		_underruns_window = 0

func _record_healthy_tick() -> void:
	_healthy_ticks += 1
	# Relax target buffer depth downward after ~4 seconds of clean delivery
	if _healthy_ticks >= 240:
		_healthy_ticks = 0
		_underruns_window = 0
		if target_depth > MIN_TARGET_DEPTH and target_depth > DEFAULT_TARGET_DEPTH:
			target_depth -= 1

func get_input() -> Dictionary:
	# Drop any stale items that somehow slipped behind last_processed_seq
	while not _queue.is_empty():
		var head_seq := int(_queue[0]["seq"])
		if last_processed_seq >= 0 and head_seq <= last_processed_seq:
			_queue.pop_front()
			_queued_sequences.erase(head_seq)
		else:
			break

	# Brief initial prime so a single jittered packet at spawn does not underrun
	if not _primed:
		if _queue.size() < mini(target_depth, 2):
			if _queue.is_empty():
				return _make_synthetic_continuation()
			_gap_wait_ticks += 1
			if _gap_wait_ticks < MAX_GAP_WAIT_TICKS:
				return _make_synthetic_continuation()
		_primed = true
		_gap_wait_ticks = 0

	if _queue.is_empty():
		_record_underrun()
		return _make_synthetic_continuation()

	var front_seq := int(_queue[0]["seq"])
	if _next_expected_seq < 0:
		_next_expected_seq = front_seq

	# If there is a sequence gap (missing packet), wait briefly for out-of-order arrival
	# unless the queue already has enough depth to indicate sustained loss.
	if front_seq > _next_expected_seq:
		if _queue.size() <= target_depth and _gap_wait_ticks < MAX_GAP_WAIT_TICKS:
			_gap_wait_ticks += 1
			_record_underrun()
			return _make_synthetic_continuation()
		# Give up waiting for the lost seq and skip cleanly to the earliest buffered input
		_next_expected_seq = front_seq

	_gap_wait_ticks = 0
	var cmd: Dictionary = _queue.pop_front()
	var cmd_seq := int(cmd["seq"])
	_queued_sequences.erase(cmd_seq)
	seq = cmd_seq
	last_processed_seq = cmd_seq
	_next_expected_seq = cmd_seq + 1
	_last_input = cmd
	_ticks_since_input = 0
	cmd["synthetic"] = false
	current_input = cmd
	_record_healthy_tick()
	return cmd

func size() -> int:
	return _queue.size()
