extends RigidBody3D
class_name Ball

## Authoritative networked soccer ball.
## - Server simulates live RigidBody3D physics and emits compact state snapshots.
## - Clients freeze the local RigidBody3D (kinematic) and run server-timestamped
##   cubic Hermite + quaternion slerp interpolation with short dead-reckoning and
##   optional local kick anticipation so shooting feels instantaneous over WAN.

var _last_player_hits: Array[int] = [-1, -1]
var _last_kicker_id: int = -1

# Client-side snapshot buffer & smoothing
const MAX_BUFFER_SIZE: int = 40
const MAX_EXTRAP_MS: float = 150.0
const TELEPORT_DIST: float = 10.0
const ERROR_DECAY_RATE: float = 16.0
const PRED_TIMEOUT_MS: int = 500
const HERMITE_MAX_DV: float = 5.0

var _snapshot_queue: Array[Dictionary] = []
var _last_server_tick: int = -1
var _last_reset_gen: int = -1
var _is_client_proxy: bool = false
var _gravity: float = 9.8
var _radius: float = 1.0
var _floor_y: float = -0.75

var _rendered_pos: Vector3 = Vector3.ZERO
var _rendered_quat: Quaternion = Quaternion.IDENTITY
var _replicated_lin_vel: Vector3 = Vector3.ZERO
var _replicated_ang_vel: Vector3 = Vector3.ZERO
var _has_rendered: bool = false
var _visual_err: Vector3 = Vector3.ZERO
var _was_extrapolating: bool = false
var _last_local_ack: int = -1

# Speculative local kick anticipation (client visual only)
var _pred_active: bool = false
var _pred_pos: Vector3 = Vector3.ZERO
var _pred_vel: Vector3 = Vector3.ZERO
var _pred_seq: int = -1
var _pred_kicker_id: int = -1
var _pred_start_ms: int = 0
var _pred_base_kicker_id: int = -1
var _pred_base_server_tick: int = -1
var _pred_confirm_ack_tick: int = -1
var _pred_handoff_time_ms: float = -1.0
var _pred_other_kicked: bool = false
var _pred_lead_ms: float = 0.0
var _pred_vel_dir: Vector3 = Vector3.ZERO
const MAX_PRED_LEAD_MS: float = 320.0
const PRED_LEAD_CATCHUP_RATE: float = 0.30   # Shrinks time-lead at 30% of delta -> >= 0.70x forward speed, never backwards

func _ready() -> void:
	add_to_group("ball")
	_gravity = float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8))
	for child in get_children():
		if child is CollisionShape3D and child.shape is SphereShape3D:
			_radius = (child.shape as SphereShape3D).radius
			break

	if multiplayer.multiplayer_peer != null and not multiplayer.is_server():
		_configure_as_client_proxy()

func _configure_as_client_proxy() -> void:
	_is_client_proxy = true
	# Kinematic freeze prevents local physics/gravity from fighting server snapshots
	# while keeping collision_layer intact for Area3D KickArea checks and grapple raycasts.
	freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	freeze = true
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF

func apply_hit(J: Vector3, position: Vector3, player_id: int) -> void:
	if _last_player_hits.size() > 1 and _last_player_hits[0] != player_id:
		var last_player_id = _last_player_hits[0]
		_last_player_hits[1] = last_player_id

	_last_player_hits[0] = player_id
	_last_kicker_id = player_id

	if multiplayer.is_server():
		set_meta("last_kicker_id", player_id)
		set_meta("last_kicker_team", GameState.get_team(player_id))
		set_meta("last_kick_time_sec", Time.get_ticks_msec() / 1000.0)

	apply_impulse(J, position)

func get_player(last_hit_index: int) -> int:
	if _last_player_hits.size() < 1 or (_last_player_hits.size() < 2 and last_hit_index == 1):
		return -1
	return _last_player_hits[last_hit_index]

func get_snapshot() -> Dictionary:
	return {
		"global_transform": global_transform,
		"lin_vel": linear_velocity,
		"ang_vel": angular_velocity,
		"freeze": freeze,
		"sleeping": sleeping,
		"last_kicker_id": _last_kicker_id,
	}

func apply_snapshot(snap: Dictionary) -> void:
	if snap.has("global_transform"):
		global_transform = snap["global_transform"]
	if snap.has("lin_vel"):
		_replicated_lin_vel = snap["lin_vel"]
	if snap.has("ang_vel"):
		_replicated_ang_vel = snap["ang_vel"]

func reset_net_buffer(reset_gen: int) -> void:
	_last_reset_gen = reset_gen
	_snapshot_queue.clear()
	_last_server_tick = -1
	_visual_err = Vector3.ZERO
	_was_extrapolating = false
	_pred_active = false
	_pred_confirm_ack_tick = -1
	_pred_handoff_time_ms = -1.0
	_pred_other_kicked = false
	_pred_lead_ms = 0.0
	_pred_vel_dir = Vector3.ZERO
	_has_rendered = false

func store_snapshot(snap: Dictionary, local_player_ack_seq: int = -1) -> void:
	if not _is_client_proxy and multiplayer.multiplayer_peer != null and not multiplayer.is_server():
		_configure_as_client_proxy()

	if local_player_ack_seq >= 0:
		_last_local_ack = maxi(_last_local_ack, local_player_ack_seq)

	var snap_gen := int(snap.get("reset_gen", 0))
	var snap_tick := int(snap.get("server_tick", -1))

	if _last_reset_gen >= 0 and snap_gen != _last_reset_gen:
		reset_net_buffer(snap_gen)
	elif _last_reset_gen < 0:
		_last_reset_gen = snap_gen

	if snap_tick >= 0:
		if snap_tick <= _last_server_tick:
			return
		_last_server_tick = snap_tick

	var xf: Transform3D = snap.get("global_transform", global_transform)
	var pos: Vector3 = snap.get("pos", xf.origin)
	var quat: Quaternion = snap.get("quat", xf.basis.get_rotation_quaternion()).normalized()
	var t_ms := float(snap.get("server_time_ms", Time.get_ticks_msec()))
	var lin_vel: Vector3 = snap.get("lin_vel", Vector3.ZERO)
	var ang_vel: Vector3 = snap.get("ang_vel", Vector3.ZERO)
	var is_frozen := bool(snap.get("freeze", false))
	var kicker_id := int(snap.get("last_kicker_id", -1))

	# Track server confirmation WITHOUT ending anticipation early.
	# We wait until (a) the server's PhysicsServer has integrated the impulse
	# (at least 1-2 ticks after ack_seq) AND (b) render_time_ms catches up to
	# that post-kick snapshot timestamp in interpolate_tick().
	# Ending early caused _sample_auth_state(render_time_ms) to sample pre-kick
	# buffered snapshots and pull the ball backwards!
	if _pred_active and _pred_handoff_time_ms < 0.0:
		var other_kicked := (
			snap_tick > _pred_base_server_tick
			and kicker_id != -1
			and kicker_id != _pred_kicker_id
			and kicker_id != _pred_base_kicker_id
		)
		if other_kicked:
			_pred_other_kicked = true
			_pred_handoff_time_ms = t_ms
		elif _pred_seq >= 0 and _last_local_ack >= _pred_seq:
			if _pred_confirm_ack_tick < 0:
				_pred_confirm_ack_tick = snap_tick
			# apply_impulse() is queued until the end of the physics step, so wait
			# 2 ticks after ack_seq for the kicked velocity AND position to appear.
			if snap_tick >= _pred_confirm_ack_tick + 2:
				_pred_handoff_time_ms = t_ms

	var entry := {
		"t": t_ms,
		"tick": snap_tick,
		"pos": pos,
		"quat": quat,
		"lin_vel": Vector3.ZERO if is_frozen else lin_vel,
		"ang_vel": Vector3.ZERO if is_frozen else ang_vel,
		"freeze": is_frozen,
		"last_kicker_id": kicker_id,
	}

	if _snapshot_queue.is_empty() or t_ms >= float(_snapshot_queue[_snapshot_queue.size() - 1]["t"]):
		_snapshot_queue.append(entry)
	else:
		var inserted := false
		for i in range(_snapshot_queue.size() - 1, -1, -1):
			if t_ms >= float(_snapshot_queue[i]["t"]):
				_snapshot_queue.insert(i + 1, entry)
				inserted = true
				break
		if not inserted:
			_snapshot_queue.push_front(entry)

	while _snapshot_queue.size() > MAX_BUFFER_SIZE:
		_snapshot_queue.pop_front()

func start_predicted_kick(delta_v: Vector3, shot_seq: int, kicker_id: int) -> void:
	if not _is_client_proxy:
		return
	_pred_active = true
	_pred_pos = _rendered_pos if _has_rendered else global_position
	_pred_vel = _replicated_lin_vel + delta_v
	_pred_seq = shot_seq
	_pred_kicker_id = kicker_id
	_pred_start_ms = Time.get_ticks_msec()
	_pred_base_server_tick = _last_server_tick
	_pred_base_kicker_id = int(_snapshot_queue[_snapshot_queue.size() - 1]["last_kicker_id"]) if not _snapshot_queue.is_empty() else -1
	_pred_confirm_ack_tick = -1
	_pred_handoff_time_ms = -1.0
	_pred_other_kicked = false
	_pred_lead_ms = 0.0
	_pred_vel_dir = _pred_vel.normalized() if _pred_vel.length_squared() > 1e-6 else Vector3.ZERO
	_visual_err = Vector3.ZERO

func _end_prediction_toward(auth_pos: Vector3) -> void:
	_pred_active = false
	_pred_confirm_ack_tick = -1
	_pred_handoff_time_ms = -1.0
	_pred_other_kicked = false
	var err := _rendered_pos - auth_pos
	if err.length() < TELEPORT_DIST:
		_visual_err = err
	else:
		_visual_err = Vector3.ZERO

func interpolate_tick(render_time_ms: float, delta: float) -> void:
	if not _is_client_proxy:
		return

	var dt := clampf(delta, 0.0, 0.05)

	if _pred_active:
		# Advance prediction FIRST so _rendered_pos progresses cleanly on the handoff frame.
		_pred_vel.y -= _gravity * dt
		var damp := maxf(0.0, 1.0 - linear_damp * dt)
		_pred_vel *= damp
		_pred_pos += _pred_vel * dt
		if _pred_pos.y < _floor_y + _radius:
			_pred_pos.y = _floor_y + _radius
			if _pred_vel.y < 0.0:
				_pred_vel.y = -_pred_vel.y * 0.6
		if _pred_vel.length_squared() > 1e-6:
			_pred_vel_dir = _pred_vel.normalized()
		_rendered_pos = _pred_pos
		_has_rendered = true

		var now_ms := Time.get_ticks_msec()
		var handoff_ready := _pred_handoff_time_ms >= 0.0
		var timed_out := now_ms - _pred_start_ms >= PRED_TIMEOUT_MS
		if handoff_ready or timed_out:
			if not _snapshot_queue.is_empty():
				if _pred_other_kicked or timed_out:
					_pred_lead_ms = 0.0
					var auth_pos := _sample_auth_state(render_time_ms)["pos"] as Vector3
					_end_prediction_toward(auth_pos)
				else:
					# Compute exact visual time-lead ahead of render_time_ms so handoff
					# stays at the predicted forward position instead of snapping back to
					# render_time_ms (which lags by one-way latency + interp_delay).
					var h_state := _sample_auth_state(_pred_handoff_time_ms, false)
					var auth_h_pos: Vector3 = h_state["pos"]
					var auth_h_vel: Vector3 = h_state["lin_vel"]
					var auth_speed := auth_h_vel.length()
					if auth_speed > 1.0 and auth_h_vel.dot(_pred_vel) > 0.0:
						var auth_dir := auth_h_vel / auth_speed
						var ahead_dist := (_pred_pos - auth_h_pos).dot(auth_dir)
						var desired_lead_s := clampf(ahead_dist / auth_speed, 0.0, MAX_PRED_LEAD_MS * 0.001)
						_pred_lead_ms = clampf(
							(_pred_handoff_time_ms + desired_lead_s * 1000.0) - render_time_ms,
							0.0,
							MAX_PRED_LEAD_MS
						)
						_pred_vel_dir = auth_dir
					else:
						_pred_lead_ms = 0.0
					var lead_sample := _sample_auth_state(
						render_time_ms + _pred_lead_ms,
						true,
						maxf(MAX_EXTRAP_MS, _pred_lead_ms + 50.0)
					)
					_end_prediction_toward(lead_sample["pos"] as Vector3)
					_replicated_lin_vel = lead_sample["lin_vel"]
					_replicated_ang_vel = lead_sample["ang_vel"]
					_rendered_quat = lead_sample["quat"]
			else:
				_pred_active = false
				_pred_confirm_ack_tick = -1
				_pred_handoff_time_ms = -1.0
				_pred_other_kicked = false
				_pred_lead_ms = 0.0

		global_transform = Transform3D(Basis(_rendered_quat), _rendered_pos)
		return

	if _snapshot_queue.is_empty():
		return

	# Gently shrink any remaining post-kick time-lead at <= 30% real time so the
	# ball advances at >= 0.70x forward speed while rejoining the interpolated stream.
	if _pred_lead_ms > 0.0:
		_pred_lead_ms = maxf(0.0, _pred_lead_ms - dt * 1000.0 * PRED_LEAD_CATCHUP_RATE)

	var sample_time_ms := render_time_ms + _pred_lead_ms
	var max_ex_ms := maxf(MAX_EXTRAP_MS, _pred_lead_ms + 50.0) if _pred_lead_ms > 0.0 else MAX_EXTRAP_MS
	var sampled := _sample_auth_state(sample_time_ms, true, max_ex_ms)
	var target_pos: Vector3 = sampled["pos"]
	var target_quat: Quaternion = sampled["quat"]
	var target_vel: Vector3 = sampled["lin_vel"]
	var target_ang: Vector3 = sampled["ang_vel"]
	var is_extrapolating: bool = bool(sampled["extrapolating"])
	var is_teleport: bool = bool(sampled["teleport"])

	# If the server ball bounced or was blocked/reversed, drop the time-lead immediately
	if _pred_lead_ms > 0.0 and _pred_vel_dir.length_squared() > 1e-6 and target_vel.length_squared() > 1.0:
		if target_vel.normalized().dot(_pred_vel_dir) < 0.0:
			var seam := _rendered_pos - target_pos
			_pred_lead_ms = 0.0
			sampled = _sample_auth_state(render_time_ms, true, MAX_EXTRAP_MS)
			target_pos = sampled["pos"]
			target_quat = sampled["quat"]
			target_vel = sampled["lin_vel"]
			target_ang = sampled["ang_vel"]
			is_extrapolating = bool(sampled["extrapolating"])
			is_teleport = bool(sampled["teleport"])
			if seam.length() < TELEPORT_DIST:
				_visual_err = _rendered_pos - target_pos
			else:
				_visual_err = Vector3.ZERO

	if is_teleport:
		_pred_lead_ms = 0.0
		_visual_err = Vector3.ZERO
	elif _was_extrapolating and not is_extrapolating and _has_rendered:
		var seam := _rendered_pos - target_pos
		if seam.length() < TELEPORT_DIST:
			_visual_err += seam
		else:
			_visual_err = Vector3.ZERO
	_was_extrapolating = is_extrapolating

	if _visual_err.length_squared() > 1e-6:
		_visual_err *= exp(-ERROR_DECAY_RATE * dt)
		if _visual_err.length() < 0.002:
			_visual_err = Vector3.ZERO

	_rendered_pos = target_pos + _visual_err
	_rendered_quat = target_quat
	_replicated_lin_vel = target_vel
	_replicated_ang_vel = target_ang
	_has_rendered = true

	global_transform = Transform3D(Basis(_rendered_quat), _rendered_pos)

func _sample_auth_state(render_time_ms: float, allow_pop: bool = true, max_extrap_ms: float = MAX_EXTRAP_MS) -> Dictionary:
	var start_idx := 0
	if allow_pop:
		while _snapshot_queue.size() >= 2 and float(_snapshot_queue[1]["t"]) <= render_time_ms:
			_snapshot_queue.pop_front()
	else:
		while _snapshot_queue.size() - start_idx >= 2 and float(_snapshot_queue[start_idx + 1]["t"]) <= render_time_ms:
			start_idx += 1

	var a: Dictionary = _snapshot_queue[start_idx]
	var ta := float(a["t"])

	if _snapshot_queue.size() - start_idx >= 2:
		var b: Dictionary = _snapshot_queue[start_idx + 1]
		var tb := float(b["t"])
		var pa: Vector3 = a["pos"]
		var pb: Vector3 = b["pos"]
		var qa: Quaternion = a["quat"]
		var qb: Quaternion = b["quat"]
		var va: Vector3 = a["lin_vel"]
		var vb: Vector3 = b["lin_vel"]
		var span_ms := tb - ta

		if pa.distance_to(pb) >= TELEPORT_DIST:
			return {
				"pos": pb,
				"quat": qb,
				"lin_vel": vb,
				"ang_vel": b["ang_vel"],
				"extrapolating": false,
				"teleport": true,
			}

		if span_ms > 0.001 and render_time_ms >= ta and render_time_ms <= tb:
			var alpha := clampf((render_time_ms - ta) / span_ms, 0.0, 1.0)
			var dt_s := span_ms * 0.001
			# Across sudden impulses (kicks, bounces), cubic Hermite's negative h11 term
			# can overshoot backwards — use monotonic linear interpolation instead.
			var interp_pos: Vector3 = (
				pa.lerp(pb, alpha)
				if (vb - va).length() > HERMITE_MAX_DV
				else _hermite_pos(pa, va, pb, vb, alpha, dt_s)
			)
			return {
				"pos": interp_pos,
				"quat": qa.slerp(qb, alpha).normalized(),
				"lin_vel": va.lerp(vb, alpha),
				"ang_vel": (a["ang_vel"] as Vector3).lerp(b["ang_vel"] as Vector3, alpha),
				"extrapolating": false,
				"teleport": false,
			}
		elif render_time_ms < ta:
			return {
				"pos": pa,
				"quat": qa,
				"lin_vel": va,
				"ang_vel": a["ang_vel"],
				"extrapolating": false,
				"teleport": false,
			}

	# Extrapolate briefly when packets drop/stall (with gravity & linear damp)
	var newest: Dictionary = _snapshot_queue[_snapshot_queue.size() - 1]
	var extrap_ms := clampf(render_time_ms - float(newest["t"]), 0.0, max_extrap_ms)
	var extrap_s := extrap_ms * 0.001
	var nv: Vector3 = newest["lin_vel"]
	var np: Vector3 = newest["pos"]
	var nq: Quaternion = newest["quat"]
	if not bool(newest["freeze"]) and extrap_s > 0.001:
		var damp := maxf(0.0, 1.0 - linear_damp * extrap_s)
		var proj_vel := nv * damp
		var proj_pos := np + proj_vel * extrap_s + Vector3(0.0, -0.5 * _gravity * extrap_s * extrap_s, 0.0)
		if proj_pos.y < _floor_y + _radius:
			proj_pos.y = _floor_y + _radius
		return {
			"pos": proj_pos,
			"quat": nq,
			"lin_vel": proj_vel,
			"ang_vel": newest["ang_vel"],
			"extrapolating": true,
			"teleport": false,
		}

	return {
		"pos": np,
		"quat": nq,
		"lin_vel": nv,
		"ang_vel": newest["ang_vel"],
		"extrapolating": false,
		"teleport": false,
	}

static func _hermite_pos(p0: Vector3, v0: Vector3, p1: Vector3, v1: Vector3, t: float, dt_s: float) -> Vector3:
	var t2 := t * t
	var t3 := t2 * t
	var h00 := 2.0 * t3 - 3.0 * t2 + 1.0
	var h10 := t3 - 2.0 * t2 + t
	var h01 := -2.0 * t3 + 3.0 * t2
	var h11 := t3 - t2
	return h00 * p0 + h10 * (v0 * dt_s) + h01 * p1 + h11 * (v1 * dt_s)

func stop_replication() -> void:
	var sync := get_node_or_null("MultiplayerSynchronizer")
	if sync != null:
		sync.public_visibility = false

func _physics_process(delta: float) -> void:
	if _is_client_proxy:
		return
	# Enable CCD only when the ball is moving fast (prevents tunneling through walls)
	var speed := linear_velocity.length()
	continuous_cd = speed > 18.0
