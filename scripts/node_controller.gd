class_name NodeController
extends Controller
var input_buffer : InputBuffer
var w_ball : Node
var mouse_sens: float = 0.008
var min_pitch: float = deg_to_rad(-70.0)
var max_pitch: float = deg_to_rad(75.0)

func get_snapshot() -> Dictionary:
	var player_data = player.get_snapshot()
	player_data["is_frozen"] = is_frozen
	player_data["yaw"] = look_yaw
	player_data["pitch"] = look_pitch
	player_data["node_id"] = id
	player_data["seq"] = input_buffer.last_processed_seq if (player != null and not player.is_in_group("bots")) else -1
	return player_data

func get_state() -> Dictionary:
	return {"starting_seq" : input_buffer.seq}

func set_state(data) -> void:
	if data and data.get("starting_seq"):
		input_buffer.seq = data.get("starting_seq")

func process_input(delta):
	if player == null or not is_instance_valid(player):
		return
	# Bots drive themselves in bot._physics_process(); never double-step them here.
	if player.is_in_group("bots"):
		return
	if GameState.is_paused:
		return

	var drain_count := 1
	if input_buffer is SavedInputBuffer:
		drain_count = (input_buffer as SavedInputBuffer).get_drain_count()

	for _step in range(drain_count):
		var input = _generate_input()
		if input.is_empty():
			return
		_apply_inputs(input, delta)

func reset() -> void:
	input_buffer.reset()

func freeze(toggle) -> void:
	super.freeze(toggle)
	if player:
		player.freeze(toggle)

func _init(p_player, pid, p_name, p_team, ball, i_buffer : InputBuffer):
	input_buffer = i_buffer
	w_ball = ball
	super._init(p_player, p_name, pid, p_team)

func physics_tick(delta: float) -> void:
	process_input(delta)

func _apply_inputs(input, delta, is_prediction: bool = false, is_replay: bool = false) -> void:
	if player == null or not is_instance_valid(player):
		return
	var p_input = _get_player_input(input)
	input.merge(p_input, true)

	# Ensure yaw/pitch are ALWAYS set BEFORE movement executes so server,
	# live prediction, and reconciliation replay compute identical directions.
	var cmd_yaw := float(input.get("yaw", look_yaw))
	var cmd_pitch := float(input.get("pitch", look_pitch))
	if input.has("yaw") or input.has("pitch"):
		player.set_look_rotation(cmd_yaw, cmd_pitch)
	else:
		player.set_look_rotation(look_yaw, look_pitch)

	if not input.has("cam_yaw"):
		input["cam_yaw"] = cmd_yaw

	player.apply_net_input(input)
	player.step_simulation(delta, is_prediction, is_replay)

func _generate_input() -> Dictionary:
	var input = input_buffer.get_input()
	if not input.is_empty():
		_generate_facing_direction_with_input(input)
	return input

func _get_player_input(input) -> Dictionary:
	var mov_input = _get_player_movement(input)
	return mov_input

func _get_player_movement(input) -> Dictionary:
	var mvx: float = (
		float(input.get("move_right", 0.0)) -
		float(input.get("move_left", 0.0))
	)

	var mvz: float = (
		float(input.get("move_forward", 0.0)) -
		float(input.get("move_back", 0.0))
	)

	return {
		"mvx": mvx,
		"mvz": mvz,
		"sprint": bool(input.get("sprint", false)),
		"move_magnitude": clampf(float(input.get("move_magnitude", 1.0)), 0.0, 1.0),
		"yaw": float(input.get("yaw", look_yaw)),
	}

func _generate_facing_direction_with_input(input) -> void:
	if input.has("yaw"):
		look_yaw = float(input["yaw"])
	if input.has("pitch"):
		look_pitch = clampf(float(input["pitch"]), min_pitch, max_pitch)
