extends NodeController
class_name LocalController

var last_processed_seq  := -1
var can_simulate := false
var cam : Node
var is_mobile: bool = OS.has_feature("mobile")
var applied_cmd_id := -1
var _paused := false
var _next_input_seq : int = 0
var _pending_inputs: Array[Dictionary] = []
var can_process := false

func set_paused(state: bool) -> void:
	print("SET PAUSED CALLED: ", id, " -> ", state)

	_paused = state
	cam.freeze_rotation(state)

#func process_input(delta):
	#if GameState.is_paused:
		#return
#
	#var input = input_buffer.get_input()
#
	#_apply_inputs(input, delta)


func set_position(gb_transform : Transform3D) -> void:
	super.set_position(gb_transform)
	cam.snap_to(gb_transform)

func freeze(toggle) -> void:
	#print("on: ", id)
	#print("freeze was called on with toggle: ", toggle)
	super.freeze(toggle)
	#cam.freeze_rotation(toggle)

func physics_tick(delta: float) -> void:
	player._local_physics_process(delta)
	super.physics_tick(delta)

func _apply_inputs(input, delta, is_prediction: bool = false, is_replay: bool = false) -> void:
	# On a listen-server host, is_prediction=false (authoritative).
	# On a remote client, PlayerController overrides and passes is_prediction=true.
	super._apply_inputs(input, delta, is_prediction, is_replay)

func process_tick(delta: float) -> void:
	if can_process:
		player._local_process(delta)

func _init(p_player, pid, p_name, team, c_cam, ball, joystick, i_buffer : InputBuffer):
	cam = c_cam
	cam.set_rotation_source(self)
	p_player.enable_arrow(true)
	# Must come after enable_arrow(): attach_camera() only marks the body as
	# "self" once the player knows it is the local one.
	p_player.attach_camera(c_cam, joystick)
	super._init(p_player, pid, p_name, team, ball, i_buffer)
	# `player` is set now, so FP/TP body visibility can be applied.
	cam._apply_fp_tp_self_visibility()

	# Now that super._init() has set `player`, apply FP/TP visibility.
	# This covers both the host (listen-server) and regular clients.
	if is_instance_valid(cam) and cam.has_method("_apply_fp_tp_self_visibility"):
		cam._apply_fp_tp_self_visibility()

func _generate_input() -> Dictionary:
	var input := super._generate_input()
	if _paused:
		input["move_right"] = 0.0
		input["move_left"] = 0.0
		input["move_forward"] = 0.0
		input["move_back"] = 0.0
		input["mvx"] = 0.0
		input["mvz"] = 0.0
		input["move_magnitude"] = 0.0
		input["sprint"] = false
		input["rmb"] = false
		input["dribble"] = false
		input["shoot_down"] = false
		input["shoot_up"] = false
		input["jump_pressed"] = false
		input["tackle_pressed"] = false
		input["stop_ball"] = false
		input["latch_toggle"] = false
		input["assist_pass_pressed"] = false
		input["ability_toggle"] = false
		input["ability_action1"] = false
		input["ability_action3"] = false
		input["aim_position"] = null
	return input

func _get_player_movement(input) -> Dictionary:
	if _paused:
		return {"mvx": 0.0, "mvz": 0.0, "sprint": false}
	
	if typeof(input) == TYPE_DICTIONARY and input != null:
		if input.has("mvx") and input.has("mvz"):
			return {
				"mvx": float(input["mvx"]),
				"mvz": float(input["mvz"]),
				"sprint": bool(input.get("sprint", false)),
				"move_magnitude": clampf(float(input.get("move_magnitude", 1.0)), 0.0, 1.0)
			}

	return super._get_player_movement(input)

func _generate_facing_direction_with_input(input) -> void:
	if _paused:
		return
	if typeof(input) != TYPE_DICTIONARY or input == null:
		return

	if is_mobile:
		# Touch look is owned by the camera; ignore emulated mouse motion.
		look_yaw = cam.get_cam_yaw()
		look_pitch = cam.get_cam_pitch()
	elif input.get('rmb'):
		# Direction FROM camera TO target
		var dir : Vector3 = (w_ball.global_position - player.global_position).normalized()
		look_yaw = atan2(-dir.x, -dir.z)
		look_pitch = clamp(
			asin(dir.y),
			min_pitch,
			max_pitch
		)
	else:
		var look_delta = input.get("mouse_delta")
		if look_delta == null:
			look_delta = Vector2.ZERO
		var facing = {"yaw" : look_yaw - look_delta.x * mouse_sens, 
		"pitch" : look_pitch - look_delta.y * mouse_sens}
		super._generate_facing_direction_with_input(facing)
		look_pitch = clamp(look_pitch, min_pitch, max_pitch)
	
	input["cam_yaw"] = look_yaw
	input["yaw"] = look_yaw
	input["pitch"] = look_pitch
	input["aim_position"] = player.get_aim_arrow_position() if (player and player.aim_arrow != null and bool(input.get("shoot_up", false)) and bool(input.get("rmb", false))) else null
	if player:
		input["aim_az"] = player._aim_az
		input["aim_el"] = player._aim_el
	
