class_name RemotePlayerReplicator
extends Controller

## AAA remote player entity interpolator.
## - Uses server_time_ms timestamps (immune to UDP arrival bursts / jitter).
## - Strictly rejects out-of-order and duplicate packets by server_tick.
## - Uses cubic Hermite interpolation (position + velocity) and shortest-arc angle lerp.
## - Performs short capped velocity extrapolation on packet loss with smooth error recovery.
## - Disables Godot's built-in physics interpolation on remote nodes so nothing fights it.

var _snapshot_queue: Array[Dictionary] = []
var remote_buffer_max: int = 32
var remote_interp_delay_ms: float = 80.0   # Fallback when called without NetClock render_time
const MAX_EXTRAP_MS: float = 120.0
const TELEPORT_DIST: float = 6.0
const ERROR_DECAY_RATE: float = 14.0

var _last_server_tick: int = -1
var _last_reset_gen: int = -1
var _last_rendered_pos: Vector3 = Vector3.ZERO
var _has_rendered_pos: bool = false
var _visual_err: Vector3 = Vector3.ZERO
var _was_extrapolating: bool = false
var _apply_dict: Dictionary = {}

func _init(target_player: Node3D, p_name, p_id, team_name) -> void:
	super._init(target_player, p_name, p_id, team_name)
	if is_instance_valid(player):
		# Remote players are smoothly interpolated every render frame in _process();
		# leaving Godot's built-in physics interpolation ON causes double-interpolation stutter.
		player.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF

func reset_buffer(reset_gen: int) -> void:
	_last_reset_gen = reset_gen
	_snapshot_queue.clear()
	_last_server_tick = -1
	_visual_err = Vector3.ZERO
	_was_extrapolating = false
	_has_rendered_pos = false

func store_snapshot(snap: Dictionary) -> void:
	var snap_gen := int(snap.get("reset_gen", 0))
	var snap_tick := int(snap.get("server_tick", -1))

	if _last_reset_gen >= 0 and snap_gen != _last_reset_gen:
		reset_buffer(snap_gen)
	elif _last_reset_gen < 0:
		_last_reset_gen = snap_gen

	# Reject duplicate or out-of-order packets strictly by server_tick
	if snap_tick >= 0:
		if snap_tick <= _last_server_tick:
			return
		_last_server_tick = snap_tick

	var t_ms := float(snap.get("server_time_ms", Time.get_ticks_msec()))
	var pos: Vector3 = snap.get("pos", Vector3.ZERO)
	if not snap.has("pos") and snap.has("global_transform"):
		pos = (snap["global_transform"] as Transform3D).origin

	# Maintain ascending timestamp order
	var entry := {
		"t": t_ms,
		"tick": snap_tick,
		"pos": pos,
		"vel": snap.get("vel", Vector3.ZERO) as Vector3,
		"yaw": float(snap.get("yaw", 0.0)),
		"pitch": float(snap.get("pitch", 0.0)),
		"aim_pivot_pitch": float(snap.get("aim_pivot_pitch", snap.get("pitch", 0.0))),
		"snap": snap,
	}

	if _snapshot_queue.is_empty() or t_ms >= float(_snapshot_queue[_snapshot_queue.size() - 1]["t"]):
		_snapshot_queue.append(entry)
	else:
		# Rare clock edge case: keep sorted by timestamp
		var inserted := false
		for i in range(_snapshot_queue.size() - 1, -1, -1):
			if t_ms >= float(_snapshot_queue[i]["t"]):
				_snapshot_queue.insert(i + 1, entry)
				inserted = true
				break
		if not inserted:
			_snapshot_queue.push_front(entry)

	while _snapshot_queue.size() > remote_buffer_max:
		_snapshot_queue.pop_front()

func process_tick(delta: float) -> void:
	if not is_instance_valid(player) or _snapshot_queue.is_empty():
		return
	var render_time := float(Time.get_ticks_msec()) - remote_interp_delay_ms
	process_tick_at(render_time, delta)

func process_tick_at(render_time_ms: float, delta: float) -> void:
	if not is_instance_valid(player) or _snapshot_queue.is_empty():
		return

	# Discard snapshots older than the bracket [0] <= render_time <= [1]
	while _snapshot_queue.size() >= 2 and float(_snapshot_queue[1]["t"]) <= render_time_ms:
		_snapshot_queue.pop_front()

	var target_pos: Vector3
	var target_vel: Vector3
	var target_yaw: float
	var target_pitch: float
	var target_pivot_pitch: float
	var meta_snap: Dictionary
	var is_extrapolating := false

	var a: Dictionary = _snapshot_queue[0]
	var ta := float(a["t"])

	if _snapshot_queue.size() >= 2:
		var b: Dictionary = _snapshot_queue[1]
		var tb := float(b["t"])
		var pa: Vector3 = a["pos"]
		var pb: Vector3 = b["pos"]
		var va: Vector3 = a["vel"]
		var vb: Vector3 = b["vel"]
		var span_ms := tb - ta

		if span_ms > 0.001 and render_time_ms >= ta and render_time_ms <= tb and pa.distance_to(pb) < TELEPORT_DIST:
			var alpha := clampf((render_time_ms - ta) / span_ms, 0.0, 1.0)
			var dt_s := span_ms * 0.001
			target_pos = (
				pa.lerp(pb, alpha)
				if (vb - va).length() > 5.0
				else _hermite_pos(pa, va, pb, vb, alpha, dt_s)
			)
			target_vel = va.lerp(vb, alpha)
			target_yaw = lerp_angle(float(a["yaw"]), float(b["yaw"]), alpha)
			target_pitch = lerpf(float(a["pitch"]), float(b["pitch"]), alpha)
			target_pivot_pitch = lerpf(float(a["aim_pivot_pitch"]), float(b["aim_pivot_pitch"]), alpha)
			meta_snap = b["snap"] if alpha >= 0.5 else a["snap"]
		elif render_time_ms < ta:
			target_pos = pa
			target_vel = va
			target_yaw = float(a["yaw"])
			target_pitch = float(a["pitch"])
			target_pivot_pitch = float(a["aim_pivot_pitch"])
			meta_snap = a["snap"]
		elif pa.distance_to(pb) >= TELEPORT_DIST:
			# Snap immediately across teleports (kickoff / respawn)
			target_pos = pb
			target_vel = vb
			target_yaw = float(b["yaw"])
			target_pitch = float(b["pitch"])
			target_pivot_pitch = float(b["aim_pivot_pitch"])
			meta_snap = b["snap"]
			_visual_err = Vector3.ZERO
		else:
			# Past newest buffered sample -> short capped dead-reckoning extrapolation
			var newest: Dictionary = _snapshot_queue[_snapshot_queue.size() - 1]
			var extrap_ms := clampf(render_time_ms - float(newest["t"]), 0.0, MAX_EXTRAP_MS)
			var extrap_s := extrap_ms * 0.001
			var nv: Vector3 = newest["vel"]
			var damp := exp(-2.5 * extrap_s)
			target_pos = (newest["pos"] as Vector3) + nv * extrap_s * damp
			target_vel = nv * damp
			target_yaw = float(newest["yaw"])
			target_pitch = float(newest["pitch"])
			target_pivot_pitch = float(newest["aim_pivot_pitch"])
			meta_snap = newest["snap"]
			is_extrapolating = extrap_ms > 1.0
	else:
		# Single snapshot: extrapolate briefly if render_time is slightly ahead
		var extrap_ms := clampf(render_time_ms - ta, 0.0, MAX_EXTRAP_MS)
		var extrap_s := extrap_ms * 0.001
		var va2: Vector3 = a["vel"]
		var damp2 := exp(-2.5 * extrap_s)
		target_pos = (a["pos"] as Vector3) + va2 * extrap_s * damp2
		target_vel = va2 * damp2
		target_yaw = float(a["yaw"])
		target_pitch = float(a["pitch"])
		target_pivot_pitch = float(a["aim_pivot_pitch"])
		meta_snap = a["snap"]
		is_extrapolating = extrap_ms > 1.0

	# Smoothly recover from any small seam when returning from extrapolation
	if _was_extrapolating and not is_extrapolating and _has_rendered_pos:
		var seam := _last_rendered_pos - target_pos
		if seam.length() < TELEPORT_DIST:
			_visual_err += seam
		else:
			_visual_err = Vector3.ZERO
	_was_extrapolating = is_extrapolating

	if _visual_err.length_squared() > 1e-6:
		_visual_err *= exp(-ERROR_DECAY_RATE * maxf(delta, 0.0))
		if _visual_err.length() < 0.002:
			_visual_err = Vector3.ZERO

	var final_pos := target_pos + _visual_err
	_last_rendered_pos = final_pos
	_has_rendered_pos = true

	# Reuse dictionary to avoid per-frame allocations
	_apply_dict["global_transform"] = Transform3D(Basis(Vector3.UP, target_yaw), final_pos)
	_apply_dict["pos"] = final_pos
	_apply_dict["vel"] = target_vel
	_apply_dict["yaw"] = target_yaw
	_apply_dict["pitch"] = target_pitch
	_apply_dict["aim_pivot_pitch"] = target_pivot_pitch
	_apply_dict["is_frozen"] = meta_snap.get("is_frozen", false)
	_apply_dict["owner_peer_id"] = meta_snap.get("owner_peer_id", id)
	_apply_dict["aim_active"] = meta_snap.get("aim_active", false)
	_apply_dict["charge"] = meta_snap.get("charge", 0.0)
	_apply_dict["stamina"] = meta_snap.get("stamina", 100.0)
	_apply_dict["ball_latched"] = meta_snap.get("ball_latched", false)
	_apply_dict["tackle_active"] = meta_snap.get("tackle_active", false)
	_apply_dict["tackle_cd_ui"] = meta_snap.get("tackle_cd_ui", 0.0)
	_apply_dict["assist_pass_cd_ui"] = meta_snap.get("assist_pass_cd_ui", 0.0)
	_apply_dict["has_current_ball"] = meta_snap.get("has_current_ball", false)

	player.apply_snapshot(_apply_dict)

static func _hermite_pos(p0: Vector3, v0: Vector3, p1: Vector3, v1: Vector3, t: float, dt_s: float) -> Vector3:
	var t2 := t * t
	var t3 := t2 * t
	var h00 := 2.0 * t3 - 3.0 * t2 + 1.0
	var h10 := t3 - 2.0 * t2 + t
	var h01 := -2.0 * t3 + 3.0 * t2
	var h11 := t3 - t2
	return h00 * p0 + h10 * (v0 * dt_s) + h01 * p1 + h11 * (v1 * dt_s)
