extends RefCounted
class_name NetCodec

## Compact binary protocol for high-frequency gameplay networking.
## Keeps input and snapshot packets well under UDP MTU (~1200 bytes)
## to eliminate fragmentation, reduce bandwidth, and enable packet-loss redundancy.

const PROTOCOL_VERSION: int = 1
const NO_ACK_SEQ: int = 0xFFFFFFFF

# Input packet flags (u16)
const IN_SPRINT: int = 1 << 0
const IN_RMB: int = 1 << 1
const IN_DRIBBLE: int = 1 << 2
const IN_SHOOT_DOWN: int = 1 << 3
const IN_JUMP_PRESSED: int = 1 << 4
const IN_TACKLE_PRESSED: int = 1 << 5
const IN_STOP_BALL: int = 1 << 6
const IN_SHOOT_UP: int = 1 << 7
const IN_LATCH_TOGGLE: int = 1 << 8
const IN_ASSIST_PASS: int = 1 << 9
const IN_ABILITY_TOGGLE: int = 1 << 10
const IN_ABILITY_A1: int = 1 << 11
const IN_ABILITY_A3: int = 1 << 12
const IN_HAS_AIM_RAY: int = 1 << 13

# Snapshot player flags (u16)
const PL_FROZEN: int = 1 << 0
const PL_AIM_ACTIVE: int = 1 << 1
const PL_USING_SPRINT: int = 1 << 2
const PL_BALL_LATCHED: int = 1 << 3
const PL_LATCH_MODE: int = 1 << 4
const PL_TACKLE_ACTIVE: int = 1 << 5
const PL_TACKLE_PHASING: int = 1 << 6
const PL_EXTERNAL_PULL: int = 1 << 7
const PL_ON_FLOOR: int = 1 << 8
const PL_HAS_BALL: int = 1 << 9
const PL_HAS_COOLDOWNS: int = 1 << 10
const PL_HAS_AIR_KEEP: int = 1 << 11
const PL_ABILITY_MODE: int = 1 << 12
const PL_HAS_UI_CDS: int = 1 << 13

# Snapshot ball flags (u8)
const BL_FROZEN: int = 1 << 0
const BL_SLEEPING: int = 1 << 1

const MAX_INPUTS_PER_PACKET: int = 16
const MAX_PLAYERS_PER_PACKET: int = 32
const ANGLE_RANGE: float = PI

static func _q_i8_unit(v: float) -> int:
	return int(round(clampf(v, -1.0, 1.0) * 127.0))

static func _dq_i8_unit(q: int) -> float:
	return clampf(float(q) / 127.0, -1.0, 1.0)

static func _q_u8_unit(v: float) -> int:
	return int(round(clampf(v, 0.0, 1.0) * 255.0))

static func _dq_u8_unit(q: int) -> float:
	return clampf(float(q) / 255.0, 0.0, 1.0)

static func _q_i16_angle(v: float) -> int:
	return int(round(clampf(v / ANGLE_RANGE, -1.0, 1.0) * 32767.0))

static func _dq_i16_angle(q: int) -> float:
	return (float(q) / 32767.0) * ANGLE_RANGE

static func _put_vec3(buf: StreamPeerBuffer, v: Vector3) -> void:
	buf.put_float(v.x)
	buf.put_float(v.y)
	buf.put_float(v.z)

static func _get_vec3(buf: StreamPeerBuffer) -> Vector3:
	var x := buf.get_float()
	var y := buf.get_float()
	var z := buf.get_float()
	return Vector3(x, y, z)

static func _put_quat(buf: StreamPeerBuffer, q: Quaternion) -> void:
	var n := q.normalized()
	buf.put_float(n.x)
	buf.put_float(n.y)
	buf.put_float(n.z)
	buf.put_float(n.w)

static func _get_quat(buf: StreamPeerBuffer) -> Quaternion:
	var x := buf.get_float()
	var y := buf.get_float()
	var z := buf.get_float()
	var w := buf.get_float()
	var q := Quaternion(x, y, z, w)
	if q.length_squared() < 1e-8:
		return Quaternion.IDENTITY
	return q.normalized()

static func _make_aim_transform(origin: Vector3, fwd: Vector3) -> Transform3D:
	var dir := fwd.normalized() if fwd.length_squared() > 1e-8 else Vector3.FORWARD
	var up := Vector3.UP
	if absf(dir.dot(up)) > 0.99:
		up = Vector3.RIGHT
	return Transform3D(Basis.looking_at(dir, up), origin)

# =========================================================
# INPUT BATCH (Client -> Server)
# =========================================================

static func select_inputs_to_send(pending: Array, max_count: int = MAX_INPUTS_PER_PACKET) -> Array:
	var total := pending.size()
	if total <= max_count:
		return pending
	# Always send the newest window, and preserve any older unacked entry that carries
	# a discrete edge flag if space permits (replacing nothing in the newest tail).
	var tail_start := total - max_count
	return pending.slice(tail_start, total)

static func has_discrete_edge(cmd: Dictionary) -> bool:
	return (
		bool(cmd.get("jump_pressed", false))
		or bool(cmd.get("tackle_pressed", false))
		or bool(cmd.get("stop_ball", false))
		or bool(cmd.get("shoot_up", false))
		or bool(cmd.get("latch_toggle", false))
		or bool(cmd.get("assist_pass_pressed", false))
		or bool(cmd.get("ability_toggle", false))
		or bool(cmd.get("ability_action1", false))
		or bool(cmd.get("ability_action3", false))
	)

static func encode_input_batch(inputs: Array, client_tick: int = 0) -> PackedByteArray:
	var to_send := select_inputs_to_send(inputs, MAX_INPUTS_PER_PACKET)
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u8(PROTOCOL_VERSION)
	buf.put_u32(maxi(0, client_tick))
	buf.put_u8(to_send.size())

	for item in to_send:
		if not (item is Dictionary):
			continue
		var cmd: Dictionary = item
		var seq := int(cmd.get("seq", 0))
		if seq < 0:
			seq = 0
		buf.put_u32(seq)

		var mvx: float
		var mvz: float
		if cmd.has("mvx") and cmd.has("mvz"):
			mvx = float(cmd["mvx"])
			mvz = float(cmd["mvz"])
		else:
			mvx = float(cmd.get("move_right", 0.0)) - float(cmd.get("move_left", 0.0))
			mvz = float(cmd.get("move_forward", 0.0)) - float(cmd.get("move_back", 0.0))

		buf.put_8(_q_i8_unit(mvx))
		buf.put_8(_q_i8_unit(mvz))
		buf.put_u8(_q_u8_unit(float(cmd.get("move_magnitude", 1.0))))
		buf.put_float(float(cmd.get("yaw", cmd.get("cam_yaw", 0.0))))
		buf.put_float(float(cmd.get("pitch", 0.0)))

		var flags := 0
		if bool(cmd.get("sprint", false)): flags |= IN_SPRINT
		if bool(cmd.get("rmb", false)): flags |= IN_RMB
		if bool(cmd.get("dribble", false)): flags |= IN_DRIBBLE
		if bool(cmd.get("shoot_down", false)): flags |= IN_SHOOT_DOWN
		if bool(cmd.get("jump_pressed", false)): flags |= IN_JUMP_PRESSED
		if bool(cmd.get("tackle_pressed", false)): flags |= IN_TACKLE_PRESSED
		if bool(cmd.get("stop_ball", false)): flags |= IN_STOP_BALL
		if bool(cmd.get("shoot_up", false)): flags |= IN_SHOOT_UP
		if bool(cmd.get("latch_toggle", false)): flags |= IN_LATCH_TOGGLE
		if bool(cmd.get("assist_pass_pressed", false)): flags |= IN_ASSIST_PASS
		if bool(cmd.get("ability_toggle", false)): flags |= IN_ABILITY_TOGGLE
		if bool(cmd.get("ability_action1", false)): flags |= IN_ABILITY_A1
		if bool(cmd.get("ability_action3", false)): flags |= IN_ABILITY_A3

		var aim_pos = cmd.get("aim_position", null)
		var include_aim: bool = (
			bool(cmd.get("shoot_up", false))
			and bool(cmd.get("rmb", false))
			and aim_pos is Transform3D
		)
		if include_aim:
			flags |= IN_HAS_AIM_RAY

		buf.put_u16(flags)
		buf.put_16(_q_i16_angle(float(cmd.get("aim_az", 0.0))))
		buf.put_16(_q_i16_angle(float(cmd.get("aim_el", 0.0))))

		if include_aim:
			var axf: Transform3D = aim_pos
			_put_vec3(buf, axf.origin)
			_put_vec3(buf, -axf.basis.z)

	return buf.data_array

static func decode_input_batch(data: PackedByteArray) -> Dictionary:
	if data.size() < 6:
		return {}
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data

	var ver := buf.get_u8()
	if ver != PROTOCOL_VERSION:
		return {}
	var client_tick := buf.get_u32()
	var count := mini(buf.get_u8(), MAX_INPUTS_PER_PACKET)
	var inputs: Array[Dictionary] = []

	for _i in range(count):
		if buf.get_available_bytes() < 21:
			break
		var seq := buf.get_u32()
		var mvx := _dq_i8_unit(buf.get_8())
		var mvz := _dq_i8_unit(buf.get_8())
		var mag := _dq_u8_unit(buf.get_u8())
		var yaw := buf.get_float()
		var pitch := buf.get_float()
		var flags := buf.get_u16()
		var aim_az := _dq_i16_angle(buf.get_16())
		var aim_el := _dq_i16_angle(buf.get_16())

		var aim_xf = null
		if (flags & IN_HAS_AIM_RAY) != 0:
			if buf.get_available_bytes() < 24:
				break
			var origin := _get_vec3(buf)
			var fwd := _get_vec3(buf)
			aim_xf = _make_aim_transform(origin, fwd)

		inputs.append({
			"seq": seq,
			"mvx": mvx,
			"mvz": mvz,
			"move_right": maxf(mvx, 0.0),
			"move_left": maxf(-mvx, 0.0),
			"move_forward": maxf(mvz, 0.0),
			"move_back": maxf(-mvz, 0.0),
			"move_magnitude": mag,
			"yaw": yaw,
			"pitch": pitch,
			"cam_yaw": yaw,
			"sprint": (flags & IN_SPRINT) != 0,
			"rmb": (flags & IN_RMB) != 0,
			"dribble": (flags & IN_DRIBBLE) != 0,
			"shoot_down": (flags & IN_SHOOT_DOWN) != 0,
			"jump_pressed": (flags & IN_JUMP_PRESSED) != 0,
			"tackle_pressed": (flags & IN_TACKLE_PRESSED) != 0,
			"stop_ball": (flags & IN_STOP_BALL) != 0,
			"shoot_up": (flags & IN_SHOOT_UP) != 0,
			"latch_toggle": (flags & IN_LATCH_TOGGLE) != 0,
			"assist_pass_pressed": (flags & IN_ASSIST_PASS) != 0,
			"ability_toggle": (flags & IN_ABILITY_TOGGLE) != 0,
			"ability_action1": (flags & IN_ABILITY_A1) != 0,
			"ability_action3": (flags & IN_ABILITY_A3) != 0,
			"aim_az": aim_az,
			"aim_el": aim_el,
			"aim_position": aim_xf,
		})

	return {
		"client_tick": client_tick,
		"inputs": inputs,
	}

# =========================================================
# SNAPSHOT PACKET (Server -> Clients)
# =========================================================

static func encode_snapshot(
	server_tick: int,
	server_time_ms: int,
	reset_gen: int,
	ball_snap: Dictionary,
	player_snaps: Dictionary
) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u8(PROTOCOL_VERSION)
	buf.put_u32(maxi(0, server_tick))
	buf.put_u32(server_time_ms & 0xFFFFFFFF)
	buf.put_u16(reset_gen & 0xFFFF)

	var has_ball := not ball_snap.is_empty()
	buf.put_u8(1 if has_ball else 0)
	var player_keys := player_snaps.keys()
	var pcount := mini(player_keys.size(), MAX_PLAYERS_PER_PACKET)
	buf.put_u8(pcount)

	if has_ball:
		var b_xf: Transform3D = ball_snap.get("global_transform", Transform3D.IDENTITY)
		_put_vec3(buf, b_xf.origin)
		_put_quat(buf, b_xf.basis.get_rotation_quaternion())
		_put_vec3(buf, ball_snap.get("lin_vel", Vector3.ZERO))
		_put_vec3(buf, ball_snap.get("ang_vel", Vector3.ZERO))
		var b_flags := 0
		if bool(ball_snap.get("freeze", false)): b_flags |= BL_FROZEN
		if bool(ball_snap.get("sleeping", false)): b_flags |= BL_SLEEPING
		buf.put_u8(b_flags)
		buf.put_32(int(ball_snap.get("last_kicker_id", -1)))

	for i in range(pcount):
		var k = player_keys[i]
		var s: Dictionary = player_snaps[k]
		var pid := int(k)
		var ack_seq := int(s.get("seq", -1))
		var pos: Vector3 = s.get("pos", Vector3.ZERO)
		var vel: Vector3 = s.get("vel", Vector3.ZERO)
		var yaw := float(s.get("yaw", 0.0))
		var pitch := float(s.get("pitch", 0.0))
		var pivot_pitch := float(s.get("aim_pivot_pitch", pitch))
		var charge := float(s.get("charge", 0.0))
		var stamina := float(s.get("stamina", 100.0))

		var tackle_active := bool(s.get("tackle_active", false))
		var ext_pull := bool(s.get("external_pull_active", false))
		var cd_jump := float(s.get("cd_jump", 0.0))
		var cd_shoot := float(s.get("cd_shoot", 0.0))
		var cd_tackle := float(s.get("cd_tackle", 0.0))
		var cd_move := float(s.get("cd_move", 0.0))
		var cd_assist := float(s.get("cd_assist_pass", 0.0))
		var has_cds := (cd_jump > 0.0 or cd_shoot > 0.0 or cd_tackle > 0.0 or cd_move > 0.0 or cd_assist > 0.0)
		var air_keep := float(s.get("air_momentum_keep_left", 0.0))
		var tackle_cd_ui := float(s.get("tackle_cd_ui", 0.0))
		var assist_cd_ui := float(s.get("assist_pass_cd_ui", 0.0))
		var has_ui_cds := (tackle_cd_ui > 0.0 or assist_cd_ui > 0.0)

		var flags := 0
		if bool(s.get("is_frozen", false)): flags |= PL_FROZEN
		if bool(s.get("aim_active", false)): flags |= PL_AIM_ACTIVE
		if bool(s.get("using_sprint", false)): flags |= PL_USING_SPRINT
		if bool(s.get("ball_latched", false)): flags |= PL_BALL_LATCHED
		if bool(s.get("latch_mode_active", false)): flags |= PL_LATCH_MODE
		if tackle_active: flags |= PL_TACKLE_ACTIVE
		if bool(s.get("tackle_phasing", false)): flags |= PL_TACKLE_PHASING
		if ext_pull: flags |= PL_EXTERNAL_PULL
		if bool(s.get("on_floor", false)): flags |= PL_ON_FLOOR
		if bool(s.get("has_current_ball", false)): flags |= PL_HAS_BALL
		if has_cds: flags |= PL_HAS_COOLDOWNS
		if air_keep > 0.0: flags |= PL_HAS_AIR_KEEP
		if bool(s.get("ability_mode_active", false)): flags |= PL_ABILITY_MODE
		if has_ui_cds: flags |= PL_HAS_UI_CDS

		buf.put_32(pid)
		buf.put_u32(NO_ACK_SEQ if ack_seq < 0 else ack_seq)
		_put_vec3(buf, pos)
		_put_vec3(buf, vel)
		buf.put_float(yaw)
		buf.put_float(pitch)
		buf.put_float(pivot_pitch)
		buf.put_float(charge)
		buf.put_float(stamina)
		buf.put_u16(flags)

		if tackle_active:
			_put_vec3(buf, s.get("tackle_velocity", Vector3.ZERO))
			buf.put_float(float(s.get("tackle_time_left", 0.0)))
			buf.put_float(float(s.get("tackle_steal_left", 0.0)))
		if ext_pull:
			_put_vec3(buf, s.get("external_pull_to", Vector3.ZERO))
			buf.put_float(float(s.get("external_pull_speed", 0.0)))
			buf.put_float(float(s.get("external_pull_stop_dist", 1.2)))
		if has_cds:
			buf.put_float(cd_jump)
			buf.put_float(cd_shoot)
			buf.put_float(cd_tackle)
			buf.put_float(cd_move)
			buf.put_float(cd_assist)
		if air_keep > 0.0:
			buf.put_float(air_keep)
		if has_ui_cds:
			buf.put_float(tackle_cd_ui)
			buf.put_float(assist_cd_ui)

	return buf.data_array

static func decode_snapshot(data: PackedByteArray) -> Dictionary:
	if data.size() < 13:
		return {}
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data

	var ver := buf.get_u8()
	if ver != PROTOCOL_VERSION:
		return {}
	var server_tick := buf.get_u32()
	var server_time_ms := buf.get_u32()
	var reset_gen := buf.get_u16()
	var has_ball := buf.get_u8() != 0
	var pcount := mini(buf.get_u8(), MAX_PLAYERS_PER_PACKET)

	var ball_snap := {}
	if has_ball:
		if buf.get_available_bytes() < 57:
			return {}
		var b_pos := _get_vec3(buf)
		var b_quat := _get_quat(buf)
		var b_lin := _get_vec3(buf)
		var b_ang := _get_vec3(buf)
		var b_flags := buf.get_u8()
		var last_kicker_id := buf.get_32()
		ball_snap = {
			"global_transform": Transform3D(Basis(b_quat), b_pos),
			"pos": b_pos,
			"quat": b_quat,
			"lin_vel": b_lin,
			"ang_vel": b_ang,
			"freeze": (b_flags & BL_FROZEN) != 0,
			"sleeping": (b_flags & BL_SLEEPING) != 0,
			"last_kicker_id": last_kicker_id,
			"server_tick": server_tick,
			"server_time_ms": server_time_ms,
			"reset_gen": reset_gen,
		}

	var players := {}
	for _i in range(pcount):
		if buf.get_available_bytes() < 54:
			break
		var pid := buf.get_32()
		var ack_raw := buf.get_u32()
		var ack_seq := -1 if ack_raw == NO_ACK_SEQ else int(ack_raw)
		var pos := _get_vec3(buf)
		var vel := _get_vec3(buf)
		var yaw := buf.get_float()
		var pitch := buf.get_float()
		var pivot_pitch := buf.get_float()
		var charge := buf.get_float()
		var stamina := buf.get_float()
		var flags := buf.get_u16()

		var tackle_active := (flags & PL_TACKLE_ACTIVE) != 0
		var ext_pull := (flags & PL_EXTERNAL_PULL) != 0
		var has_cds := (flags & PL_HAS_COOLDOWNS) != 0
		var has_air_keep := (flags & PL_HAS_AIR_KEEP) != 0
		var has_ui_cds := (flags & PL_HAS_UI_CDS) != 0

		var tackle_vel := Vector3.ZERO
		var tackle_time_left := 0.0
		var tackle_steal_left := 0.0
		if tackle_active:
			if buf.get_available_bytes() < 20:
				break
			tackle_vel = _get_vec3(buf)
			tackle_time_left = buf.get_float()
			tackle_steal_left = buf.get_float()

		var ext_pull_to := Vector3.ZERO
		var ext_pull_speed := 0.0
		var ext_pull_stop := 1.2
		if ext_pull:
			if buf.get_available_bytes() < 20:
				break
			ext_pull_to = _get_vec3(buf)
			ext_pull_speed = buf.get_float()
			ext_pull_stop = buf.get_float()

		var cd_jump := 0.0
		var cd_shoot := 0.0
		var cd_tackle := 0.0
		var cd_move := 0.0
		var cd_assist := 0.0
		if has_cds:
			if buf.get_available_bytes() < 20:
				break
			cd_jump = buf.get_float()
			cd_shoot = buf.get_float()
			cd_tackle = buf.get_float()
			cd_move = buf.get_float()
			cd_assist = buf.get_float()

		var air_keep := 0.0
		if has_air_keep:
			if buf.get_available_bytes() < 4:
				break
			air_keep = buf.get_float()

		var tackle_cd_ui := 0.0
		var assist_cd_ui := 0.0
		if has_ui_cds:
			if buf.get_available_bytes() < 8:
				break
			tackle_cd_ui = buf.get_float()
			assist_cd_ui = buf.get_float()

		players[pid] = {
			"owner_peer_id": pid,
			"seq": ack_seq,
			"server_tick": server_tick,
			"server_time_ms": server_time_ms,
			"reset_gen": reset_gen,
			"pos": pos,
			"vel": vel,
			"yaw": yaw,
			"pitch": pitch,
			"aim_pivot_pitch": pivot_pitch,
			"global_transform": Transform3D(Basis(Vector3.UP, yaw), pos),
			"charge": charge,
			"stamina": stamina,
			"is_frozen": (flags & PL_FROZEN) != 0,
			"aim_active": (flags & PL_AIM_ACTIVE) != 0,
			"using_sprint": (flags & PL_USING_SPRINT) != 0,
			"ball_latched": (flags & PL_BALL_LATCHED) != 0,
			"latch_mode_active": (flags & PL_LATCH_MODE) != 0,
			"tackle_active": tackle_active,
			"tackle_phasing": (flags & PL_TACKLE_PHASING) != 0,
			"external_pull_active": ext_pull,
			"on_floor": (flags & PL_ON_FLOOR) != 0,
			"has_current_ball": (flags & PL_HAS_BALL) != 0,
			"ability_mode_active": (flags & PL_ABILITY_MODE) != 0,
			"tackle_velocity": tackle_vel,
			"tackle_time_left": tackle_time_left,
			"tackle_steal_left": tackle_steal_left,
			"external_pull_to": ext_pull_to,
			"external_pull_speed": ext_pull_speed,
			"external_pull_stop_dist": ext_pull_stop,
			"cd_jump": cd_jump,
			"cd_shoot": cd_shoot,
			"cd_tackle": cd_tackle,
			"cd_move": cd_move,
			"cd_assist_pass": cd_assist,
			"air_momentum_keep_left": air_keep,
			"tackle_cd_ui": tackle_cd_ui,
			"assist_pass_cd_ui": assist_cd_ui,
		}

	return {
		"server_tick": server_tick,
		"server_time_ms": server_time_ms,
		"reset_gen": reset_gen,
		"ball": ball_snap,
		"players": players,
	}

# =========================================================
# CLOCK SYNC PING / PONG
# =========================================================

static func encode_ping(client_send_ms: int) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u8(PROTOCOL_VERSION)
	buf.put_u32(client_send_ms & 0xFFFFFFFF)
	return buf.data_array

static func decode_ping(data: PackedByteArray) -> int:
	if data.size() < 5:
		return -1
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data
	if buf.get_u8() != PROTOCOL_VERSION:
		return -1
	return int(buf.get_u32())

static func encode_pong(client_send_ms: int, server_time_ms: int, server_tick: int) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u8(PROTOCOL_VERSION)
	buf.put_u32(client_send_ms & 0xFFFFFFFF)
	buf.put_u32(server_time_ms & 0xFFFFFFFF)
	buf.put_u32(maxi(0, server_tick))
	return buf.data_array

static func decode_pong(data: PackedByteArray) -> Dictionary:
	if data.size() < 13:
		return {}
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data
	if buf.get_u8() != PROTOCOL_VERSION:
		return {}
	return {
		"client_send_ms": int(buf.get_u32()),
		"server_time_ms": int(buf.get_u32()),
		"server_tick": int(buf.get_u32()),
	}
