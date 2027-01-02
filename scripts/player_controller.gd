extends LocalController
class_name PlayerController

## Local client player controller implementing AAA client-side prediction,
## redundant 60Hz input streaming, and server reconciliation with smooth
## visual error correction.

signal on_reconciled(error_delta, new_transform, is_teleport)
signal on_predicted(new_transform)

var network: Node
var _latest_local_snapshot: Dictionary = {}
var _latest_local_snapshot_tick: int = -1
var _current_reset_gen: int = -1
var _last_acked_seq: int = -1
var _latest_received_ack_seq: int = -1
var _fixed_dt: float = 1.0 / 60.0
var _scheduler: JobScheduler
var _client_tick: int = 0

var _input_sent_times: Dictionary = {}
const MAX_PENDING_INPUTS: int = 120
var _truncated_up_to_seq: int = -1
var _is_pending_reset: bool = false

# Exposed for ball kick anticipation cleanup (updated immediately on packet arrival)
var last_acked_seq: int:
	get:
		return maxi(_last_acked_seq, _latest_received_ack_seq)

func start_process() -> void:
	can_process = true

func stop_process() -> void:
	can_process = false

func store_snapshot(snap: Dictionary) -> void:
	var snap_gen := int(snap.get("reset_gen", 0))
	var snap_tick := int(snap.get("server_tick", -1))
	var snap_ack := int(snap.get("seq", snap.get("last_server_seq", -1)))

	if _current_reset_gen >= 0 and snap_gen != _current_reset_gen:
		_current_reset_gen = snap_gen
		_latest_local_snapshot_tick = snap_tick
		_latest_local_snapshot = snap
		_is_pending_reset = true
		if snap_ack >= 0:
			_latest_received_ack_seq = maxi(_latest_received_ack_seq, snap_ack)
		return

	if _current_reset_gen < 0:
		_current_reset_gen = snap_gen

	# Strict monotonic ordering guard by server_tick (never drop seq == 0,
	# never overwrite newer state with a duplicate or out-of-order snapshot).
	if snap_tick >= 0:
		if snap_tick <= _latest_local_snapshot_tick:
			return
		_latest_local_snapshot_tick = snap_tick
		_latest_local_snapshot = snap
		if snap_ack >= 0:
			_latest_received_ack_seq = maxi(_latest_received_ack_seq, snap_ack)
		return

	# Legacy fallback if server_tick is absent
	if snap_ack < 0:
		return
	if snap_ack > _latest_local_snapshot_tick:
		_latest_local_snapshot_tick = snap_ack
		_latest_local_snapshot = snap
		_latest_received_ack_seq = maxi(_latest_received_ack_seq, snap_ack)

func on_server_reset(reset_gen: int) -> void:
	_current_reset_gen = reset_gen
	_pending_inputs.clear()
	_latest_local_snapshot = {}
	_is_pending_reset = false
	if is_instance_valid(player) and player.has_method("reset_motion_state"):
		player.reset_motion_state()

func _init(p_player, pid, p_name, team_name, c_cam, ball, joystick, net, i_buffer: LocalInputBuffer, scheduler: JobScheduler):
	_scheduler = scheduler
	network = net
	var hz := float(ProjectSettings.get_setting("physics/common/physics_ticks_per_second"))
	_fixed_dt = 1.0 / maxf(hz, 1.0)
	super._init(p_player, pid, p_name, team_name, c_cam, ball, joystick, i_buffer)

func physics_tick(delta: float) -> void:
	if not can_process or not is_instance_valid(player):
		return
	_client_tick += 1
	_reconcile_player(player)
	player._local_physics_process(delta)
	process_input(_fixed_dt)
	# Send compact redundant binary input batch immediately on every physics tick
	# (eliminates up to 50ms of old 20Hz timer latency).
	network.submit_input(_pending_inputs, _client_tick)

func process_input(delta: float) -> void:
	var input := _generate_input()
	if not input.has("yaw"):
		input["yaw"] = look_yaw
	if not input.has("pitch"):
		input["pitch"] = look_pitch
	if not input.has("cam_yaw"):
		input["cam_yaw"] = look_yaw

	# Keep live prediction and stored input identical (using local quantized axes? No, exact floats).
	_apply_inputs(input, delta, true, false)

	var stored := input.duplicate(true)
	_pending_inputs.append(stored)
	var seq := int(input.get("seq", -1))
	if seq >= 0:
		_input_sent_times[seq] = Time.get_ticks_msec()
		if _input_sent_times.size() > 240:
			var cutoff_seq := seq - 180
			for k in _input_sent_times.keys().duplicate():
				if int(k) < cutoff_seq:
					_input_sent_times.erase(k)

	if _pending_inputs.size() > MAX_PENDING_INPUTS:
		var cutoff := _pending_inputs.size() - MAX_PENDING_INPUTS
		_truncated_up_to_seq = int((_pending_inputs[cutoff - 1] as Dictionary).get("seq", _truncated_up_to_seq))
		_pending_inputs = _pending_inputs.slice(cutoff, _pending_inputs.size())

	on_predicted.emit(player.global_transform)

func _reconcile_player(me: Node) -> void:
	if _latest_local_snapshot.is_empty():
		return
	var snap := _latest_local_snapshot
	_latest_local_snapshot = {}
	var is_forced_reset := _is_pending_reset
	_is_pending_reset = false
	_reconcile_local(me, snap, is_forced_reset)

func _reconcile_local(p: Node3D, snap: Dictionary, is_forced_reset: bool) -> void:
	var pre_pos := p.global_position
	var ack_seq := int(snap.get("seq", -1))
	if ack_seq >= 0:
		_last_acked_seq = maxi(_last_acked_seq, ack_seq)

	# Restore full authoritative simulation state WITHOUT overwriting local camera look angles.
	if p.has_method("apply_authoritative_state"):
		p.apply_authoritative_state(snap)
	else:
		p.global_transform = _snap_to_xform(snap, p)
	freeze(bool(snap.get("is_frozen", false)))

	if is_forced_reset:
		_pending_inputs.clear()
		if is_mobile and is_instance_valid(cam):
			look_yaw = cam.get_cam_yaw()
			look_pitch = cam.get_cam_pitch()
		p.set_look_rotation(look_yaw, look_pitch)
		on_reconciled.emit(Vector3.ZERO, p.global_transform, true)
		return

	# Discard all inputs already processed by the server.
	if ack_seq >= 0:
		var i := 0
		while i < _pending_inputs.size():
			var seq := int((_pending_inputs[i] as Dictionary).get("seq", -1))
			if seq <= ack_seq:
				_pending_inputs.remove_at(i)
			else:
				i += 1

	# Replay unacknowledged inputs deterministically using each command's OWN recorded yaw/pitch.
	var saved_yaw := look_yaw
	var saved_pitch := look_pitch
	for cmd in _pending_inputs:
		_apply_inputs(cmd, _fixed_dt, true, true)
	# Restore live camera facing so replay never hijacks local look direction.
	look_yaw = saved_yaw
	look_pitch = saved_pitch
	if is_mobile and is_instance_valid(cam):
		look_yaw = cam.get_cam_yaw()
		look_pitch = cam.get_cam_pitch()
	p.set_look_rotation(look_yaw, look_pitch)

	var error_delta := pre_pos - p.global_position
	on_reconciled.emit(error_delta, p.global_transform, false)

func set_position(gb_transform: Transform3D) -> void:
	super.set_position(gb_transform)
	if is_instance_valid(player) and player.has_method("reset_motion_state"):
		player.reset_motion_state()
	_pending_inputs.clear()

func set_paused(state: bool) -> void:
	super.set_paused(state)
