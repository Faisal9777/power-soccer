extends Node
const NetCodec := preload("res://scripts/multiplayer/net_codec.gd")
const NetClock := preload("res://scripts/multiplayer/net_clock.gd")

var GameClient := load("res://scripts/multiplayer/game_client.gd")

signal local_controller_created


#  --- networking config ---
@export var server_peer_id: int = 1

# Name of the RPC on your network endpoint that sends a single input command to the server.
# Change this string to match whatever your server endpoint exposes.
# (Many people use: "receive_network_input" or "receive_client_input" or "sv_receive_input")
@export var input_rpc_name: StringName = &"receive_network_input"

# How far "behind" we render remote players for smooth interpolation (ms)
@export var deadzone := 0.02
@export var snap_dist := 2.5
const C = preload("res://scripts/shared/scene.gd")
var player_scene:= C.PLAYER
var bot_player_scene:= C.BOT

var init_phase_completed := false
var server_data_completed := false
var _game : Node
var _can_network := true
var _local_pause: bool = false
var p_controller : PlayerController
var controllers : Array = []
var current_snapshots : Dictionary

var blue_sp : Node
var red_sp : Node
var ball : Node
var state : Node
var scoreboard : Control

var proxy : Node
var joystick : Node
var anchor: Node3D

# --- assigned/managed externally ---
# You can set this from your World script when players spawn.
var _players: Dictionary[int, Node] = {}  # peer_id -> Player node
# --- local prediction/reconciliation ---
var _pending_inputs: Array[Dictionary] = []   # only for LOCAL player
var _next_input_seq: int = -1

var _latest_local_snapshot: Dictionary = {}   # newest snapshot waiting to reconcile
var _latest_local_snapshot_id: int = -1       # ordering guard (server_tick or last_server_seq)
var _net_objects : Array
# --- remote interpolation buffer ---
# peer_id -> Array of { "t": int(ms), "xform": Transform3D, "snap": Dictionary }
var _remote_buf: Dictionary[int, Array] = {}

var _my_id: int = -1
var _fixed_dt: float = 1.0 / 60.0
var _net_clock: NetClock = NetClock.new()
var _net_sync: Node = null
var _ping_accum: float = 0.0
var _startup_pings_left: int = 5
var _last_reset_gen: int = -1

const PING_INTERVAL_SEC: float = 0.5
const STARTUP_PING_INTERVAL_SEC: float = 0.1

@onready var _network_endpoint: Node = get_parent()

func set_local_pause(p):
	_local_pause = p

func process_input(cmd: Dictionary, peer_id : int) -> void:
	_store_snapshots(cmd)

func process_input_dictionary(msg : int, value : Dictionary) -> void:
	if msg == NetCodes.Msg.GAME_BEGIN:
		if _game == null:
			return
		_handle_reset_message(value)
		if not _game.on_game_ready.is_connected(_on_game_ready):
			_game.on_game_ready.connect(_on_game_ready)
		_game.start_game(value)
	
	elif msg == NetCodes.Msg.INIT_BEGIN:
		sync_init(value)
	
	elif msg == NetCodes.Msg.GAME_END:
		_game.end_game(value)
	
	elif msg == NetCodes.Msg.SNAPSHOTS:
		_store_snapshots(value)
	elif msg == NetCodes.Msg.INGAME_STATE:
		if state != null and state.has_method("apply_snapshot"):
			state.apply_snapshot(value)
	elif msg == NetCodes.Msg.ROUND_START:
		_handle_reset_message(value)
		_game.start_game(value)
	elif msg == NetCodes.state_message.CHANGE_STATE:
		var state_info = value.get("value")
		StateHandler.change_state(state_info.get("state"), state_info.get("state_data"))

func handle_data(value) -> StateResponse:
	process_input_dictionary(value.get("message"), value.get("value"))
	return StateResponse.success()

# ---------- Public API (call these from your world/spawner) ----------
func set_players(players: Dictionary) -> void:
	_players = players

func register_player(peer_id: int, player: Node) -> void:
	_players[peer_id] = player

func submit_input(inputs: Array, client_tick: int = 0) -> void:
	if not _can_network or _net_sync == null or inputs.is_empty():
		return
	var payload := NetCodec.encode_input_batch(inputs, client_tick)
	_net_sync.send_input_bin(payload)

func get_net_clock() -> NetClock:
	return _net_clock

# ---------- Snapshot receive entry points ----------
# Your network endpoint can forward server snapshots into either of these.
# I’m providing BOTH names so you can wire it easily.
func process_snapshots(snapshots: Dictionary, server_id: int) -> void:
	
	_store_snapshots(snapshots)

func receive_network_input(snapshots: Dictionary, server_id: int) -> void:
	_store_snapshots(snapshots)


func init(p : Node3D,
	score_board : Control,
	ingame: Node,
	blue_spawns: Node3D,
	red_spawns: Node3D,
	ball_scene: Node3D,
	net_objects,
	j_stick) -> void:
	proxy = p
	joystick = get_node("/root/World/CanvasLayer/UI/JoyStick") 
	blue_sp = blue_spawns
	red_sp = red_spawns
	ball = ball_scene
	_net_objects = net_objects
	state = ingame
	scoreboard = score_board 
	
	init_phase_completed = true
	GameState.is_paused = false
	_evaluate_all_phases()

func sync_init(value):
	GameState.roster = value
	server_data_completed = true
	#var ball_path = value.get("ball_path")
	#ball = get_node_or_null(ball_path)
	_evaluate_all_phases()


func _ready() -> void:
	process_physics_priority = 0
	StateHandler.register_state(self)
	_my_id = multiplayer.get_unique_id()
	var hz := float(ProjectSettings.get_setting("physics/common/physics_ticks_per_second"))
	_fixed_dt = 1.0 / max(1.0, hz)
	_net_sync = SessionManager.get_network_sync()
	if _net_sync != null:
		_net_sync.register_client_handlers(_on_snapshot_bin, _on_pong_bin)

func _exit_tree() -> void:
	if _net_sync != null:
		_net_sync.clear_client_handlers()

func _on_pong_bin(payload: PackedByteArray) -> void:
	var pong := NetCodec.decode_pong(payload)
	if pong.is_empty():
		return
	_net_clock.record_pong(int(pong["client_send_ms"]), int(pong["server_time_ms"]))

func _on_snapshot_bin(payload: PackedByteArray) -> void:
	var decoded := NetCodec.decode_snapshot(payload)
	if decoded.is_empty():
		return
	_apply_binary_snapshot(decoded)

func _handle_reset_message(value: Dictionary) -> void:
	if not value.has("reset_gen"):
		return
	var gen := int(value["reset_gen"])
	if gen != _last_reset_gen:
		_last_reset_gen = gen
		_apply_world_reset(gen)

func _apply_world_reset(gen: int) -> void:
	if is_instance_valid(ball) and ball.has_method("reset_net_buffer"):
		ball.reset_net_buffer(gen)
	for controller in controllers:
		if controller == p_controller:
			controller.on_server_reset(gen)
		elif controller.has_method("reset_buffer"):
			controller.reset_buffer(gen)

func _apply_binary_snapshot(snap: Dictionary) -> void:
	var server_time_ms := int(snap.get("server_time_ms", Time.get_ticks_msec()))
	var reset_gen := int(snap.get("reset_gen", 0))
	_net_clock.observe_snapshot(server_time_ms)

	if _last_reset_gen >= 0 and reset_gen != _last_reset_gen:
		_last_reset_gen = reset_gen
		_apply_world_reset(reset_gen)
	elif _last_reset_gen < 0:
		_last_reset_gen = reset_gen

	var player_snaps: Dictionary = snap.get("players", {})
	for k in player_snaps.keys():
		var node_id_int := int(k)
		var c_id := ArrayUtils.find(controllers, node_id_int)
		if c_id == -1:
			continue
		controllers[c_id].store_snapshot(player_snaps[k])

	var ball_snap: Dictionary = snap.get("ball", {})
	if not ball_snap.is_empty() and is_instance_valid(ball):
		if ball.has_method("store_snapshot"):
			var local_ack := p_controller.last_acked_seq if p_controller != null else -1
			ball.store_snapshot(ball_snap, local_ack)
		elif ball.has_method("apply_snapshot"):
			ball.apply_snapshot(ball_snap)

# ---------- Main loop ----------
func _physics_process(delta: float) -> void:
	if p_controller:
		p_controller.physics_tick(delta)

func _show_game() -> void:
	LoadingUI.hide_loading()
	p_controller.start_process()

func _on_game_ready() -> void:
	_show_game()
	_startup_pings_left = 5
	_ping_accum = STARTUP_PING_INTERVAL_SEC
	# Must be RELIABLE: if this drops on cloud, the server never starts the countdown
	# and every player stays frozen at kickoff (or after a goal).
	_send_network(NetCodes.Msg.GAME_READY, {"id" : multiplayer.get_unique_id()})

func get_local_controller() -> LocalController:
	return p_controller

func _process(delta: float) -> void:
	_net_clock.update(delta)

	if _net_sync != null and _can_network:
		_ping_accum += delta
		var interval := STARTUP_PING_INTERVAL_SEC if _startup_pings_left > 0 else PING_INTERVAL_SEC
		if _ping_accum >= interval:
			_ping_accum = 0.0
			if _startup_pings_left > 0:
				_startup_pings_left -= 1
			_net_sync.send_ping_bin(NetCodec.encode_ping(Time.get_ticks_msec()))

	var render_time_ms := _net_clock.get_render_time_ms()
	if is_instance_valid(ball) and ball.has_method("interpolate_tick"):
		ball.interpolate_tick(render_time_ms, delta)

	if controllers and controllers.size() > 0:
		for controller in controllers:
			if controller.has_method("process_tick_at"):
				controller.process_tick_at(render_time_ms, delta)
			else:
				controller.process_tick(delta)
	

func _evaluate_all_phases() -> void:
	if init_phase_completed and server_data_completed:
		_resolve_players_from_roster(GameState.roster)
		_send_network(NetCodes.Msg.INIT_DONE, {"id" : multiplayer.get_unique_id()})

# ---------- Snapshot storage (legacy Variant fallback) ----------
func _store_snapshots(snapshots: Dictionary) -> void:
	for net_obj in _net_objects:
		var snap = snapshots.get(net_obj.name)
		if snap:
			if net_obj.has_method("store_snapshot"):
				net_obj.store_snapshot(snap)
			else:
				net_obj.apply_snapshot(snap)
	current_snapshots = snapshots.get("players", {})
	for k in current_snapshots.keys():
		var node_id_int := int(k)
		var c_id = ArrayUtils.find(controllers, node_id_int)
		if c_id == -1:
			continue
		var controller = controllers[c_id]
		if not controller:
			continue
		controller.store_snapshot(current_snapshots[k])

func _resolve_player(id, rec, scene_to_use) -> Node:
	var world := get_parent()
	if bool(rec.get("is_bot", false)) and bot_player_scene:
		scene_to_use = bot_player_scene

	if scene_to_use == null:
		push_error("No player scene assigned (player_scene / bot_player_scene)")
		return

	var p: Node = load(scene_to_use).instantiate()

	var display_name := String(rec.get("name", GameState.player_name))
	p.name = display_name

	p.set_multiplayer_authority(1)
	p.owner_peer_id = id

	world.players_root.add_child(p, true)

	var ability_id := String(rec.get("ability", "grapple"))  # default
	if p is Player:
		(p as Player).ability_id = StringName(ability_id) 
	return p 

func _resolve_players_from_roster(rosters) -> void:
	# Build unresolved list first
	var scene_to_use := player_scene
	for k in rosters.keys():
		var entry := rosters[k] as Dictionary
		var peer_id = int(k)
		var node_id := int(entry.get("player_id"))
		var ppath: NodePath = entry.get("player_path", NodePath(""))
		var team = entry.get("team")
		var name = entry.get("name")
		if ppath.is_empty():
			print("Roster peer ", node_id, " has EMPTY player_path")
			continue

		var node := _resolve_player(node_id, entry, scene_to_use)
		if peer_id == multiplayer.get_unique_id():
			node.externally_stepped = true
			var scheduler = JobScheduler.new()
			scheduler.name = "JobScheduler"
			add_child(scheduler)
			var cam = get_node_or_null(ObjectPath.CAMERA) as Camera3D
			cam.init(proxy, joystick)
			var input_source = NodeUtils.init_input_source(self)
			input_source.move_stick = joystick
			input_source.process_physics_priority = -10
			cam.shoot_drag_cancelled.connect(input_source.suppress_next_shoot_release)
			var input_buffer = LocalInputBuffer.new(input_source)
			var world := get_node_or_null("/root/World")
			if world:
				input_buffer.world_node = world
			p_controller = PlayerController.new(node, node_id, name, team, cam, ball, joystick, self, input_buffer, scheduler)
			proxy.init(node, p_controller)
			controllers.append(p_controller)
		else:
			controllers.append(RemotePlayerReplicator.new(node, name, node_id, team))

		if node != null:
			_players[k] = node
	_game = GameClient.new()
	add_child(_game)
	_game.setup(state, scoreboard, controllers)
	local_controller_created.emit()


func _send_network(msg, value) -> void:
	if _can_network:
		_network_endpoint.rpc_id(server_peer_id, NetCodes.Rpc.INPUT_STREAM, msg, value)

#func _send_network_id(sender_id, msg, inputs) -> void:
	#
	##debug start
	#var keep_count: int = clampi(debug_input_length, 0, inputs.size())
	#inputs = inputs.slice(inputs.size() - keep_count, inputs.size())
	##debugg end
	#
	#var value = {"value": {"inputs" : inputs, "id" : sender_id}, "message" : msg}
	#if _can_network:
		#if Input.is_action_pressed("debug"):
		##StateHandler.send_data_id(msg, value)
			##print("[server] player=", p_controller.id, " seqs=", inputs.map(func(i): return int(i.get("seq", -1)) if i is Dictionary else -1))
			#print("[server] player=", p_controller.id, " seqs=", inputs[0].get("seq"))
			#StateHandler.send_data(value)
		##StateHandler.send_movement_id(msg, value)

func _send_network_id(sender_id, msg, inputs) -> void:
	var value = {"value": {"inputs" : inputs, "id" : sender_id}, "message" : msg}
	if _can_network:
		StateHandler.send_data(value)
 
func _get_player_controller() -> PlayerController:
	return p_controller
