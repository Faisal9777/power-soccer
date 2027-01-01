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
	return player_data

func get_state() -> Dictionary:
	return {"starting_seq" : input_buffer.seq}

func set_state(data) -> void:
	if data and data.get("starting_seq"):
		input_buffer.seq = data.get("starting_seq")

func process_input(delta):
	if GameState.is_paused:
		return
	var input = _generate_input()
	if input.is_empty():
		return
	
	#if input.get("debug") and input.get("jump_pressed"):
		#print("for the seq: ", input.get("seq"), " jump pressed: ", input.get("jump_pressed"))
	
	_apply_inputs(input, delta)

func reset() -> void:
	input_buffer.reset()

func freeze(toggle) -> void:
	super.freeze(toggle)
	if player and player.is_in_group("bots"):
		player.freeze(toggle)

func _init(p_player, pid, p_name, p_team, ball, i_buffer : InputBuffer):
	input_buffer = i_buffer
	w_ball = ball
	super._init(p_player, p_name, pid, p_team)

func physics_tick(delta: float) -> void:
	process_input(delta)


func _apply_inputs(input, delta) -> void:
	# With no newly queued command, preserve the last accepted facing rather than
	# interpreting an empty packet gap as an explicit yaw/pitch of zero.
	var p_input = _get_player_input(input)
	input.merge(p_input)
	if not is_frozen:
		# The server applies gravity in Player.simulate_server(); a predicting client
		# must apply the same movement-only gravity step here.
		player.handle_movement(p_input, delta, not player.get_tree().get_multiplayer().is_server())
	if not input.is_empty():
		player.set_look_rotation(look_yaw, look_pitch)
		# On the listen-server, simulate_server() reads actions from player._net.
		# Feed the input dict into _net so actions (jump, shoot, tackle, latch, etc.)
		# are processed on the same tick they arrive from LocalInputBuffer.
		player.apply_net_input(input)
	#if GameState.is_dedicated:
		#print("node controller, applied input in the server for the player: ", id, " of the seq; ", input.get("seq"))

func _generate_input() -> Dictionary:
	var input = input_buffer.get_input()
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
		"move_magnitude": clampf(float(input.get("move_magnitude", 1.0)), 0.0, 1.0)
	}

func _generate_facing_direction_with_input(input) -> void:
	look_yaw = input.get("yaw", 0)
	look_pitch = input.get("pitch", 0)
