# res://scripts/multiplayer/world_server.gd
extends Node
const NetCodec := preload("res://scripts/multiplayer/net_codec.gd")

var GameServer := load("res://scripts/multiplayer/game_server.gd")
var _players: Dictionary[int, CharacterBody3D] = {}
var _players_input: Dictionary = {}
var _input_accum: float = 0.0
var _network_endpoint : Node
var _peers_ready := 0
var _is_also_player := false
var _game : Node
var _client_game : Node
var _net_objects : Array
var GameClient := load("res://scripts/multiplayer/game_client.gd")
var p_controller : LocalController
var controllers : Array = []
var broadcast_id : int = -1
var ball: Node
var _ingame_state: Node = null
var player_to_remove := []
# Input/snapshot pumping
const SNAPSHOT_DIVISOR: int = 1   # 1 = 60Hz snapshots, 2 = 30Hz snapshots
const INGAME_SYNC_INTERVAL_SEC: float = 0.25
const INIT_DONE_TIMEOUT_SEC: float = 8.0
const READY_WAIT_TIMEOUT_SEC: float = 4.0
var _server_tick: int = 0
var _reset_gen: int = 0
var _last_ingame_discrete_sig: Array = []
var _ingame_sync_accum: float = 0.0
var _net_sync: Node = null
var _init_done_peers: Dictionary = {}
var _ready_peers: Dictionary = {}
var _waiting_for_init: bool = true
var _waiting_for_game_ready: bool = false
var _init_wait_elapsed: float = 0.0
var _ready_wait_elapsed: float = 0.0
var last_server_seq:= {}
var _last_action_seq_by_peer: Dictionary = {}
var can_process := false
var _replication_manager : ReplicationManager


func start_init(players: Dictionary,
	score_board : Control,
	ingame: Node,
	replication_manager : ReplicationManager,
	blue_spawns: Node3D,
	red_spawns: Node3D,
	ball_spawn: Node3D,
	ball_scene: Node3D,
	net_objects,
	match_len_sec: int,
	goal_limit: int,
	roster: Dictionary,
	joystick : Node) -> void:
	var Joystick : Node = get_node("/root/World/CanvasLayer/UI/JoyStick")

	ball = ball_scene
	_ingame_state = ingame
	GameState.is_paused = false   # <-- added: world_client.gd's init() does this, start_init() never did

	_net_objects = net_objects
	if GameState.roster.has(1):
		_is_also_player = true
	_players = players
	ingame.set_roster(GameState.roster)
	_replication_manager = replication_manager
	_player_controller_setup(roster, ball_scene, Joystick, controllers)
	_game = GameServer.new()
	add_child(_game)
	# Give Game everything it needs *before* it's added (so _ready can safely use them)
	_game.setup({
			"duration_sec": match_len_sec,
			"goal_limit":   goal_limit
		}, blue_spawns, red_spawns, ball_spawn, ball_scene, ingame, controllers)
	_game.game_end.connect(_on_game_end)
	#_debug_data(roster, ingame, ball_scene, blue_spawns, red_spawns)
	var data := {"roster" : roster, "ball_path" : ball_scene.get_path()}
	if _is_also_player:
		_init_done_peers[1] = true
		_client_game = NodeUtils.create_game_client(self, GameClient, "GameClient", ingame, score_board, controllers)
	print("world server: sending init data to client, roster has user id: ", roster.get("user_id", null) !=null)
	var change_msg := {"message" : NetCodes.state_message.CHANGE_STATE,"value" : {"state" : NetCodes.States.WORLD,"state_data" : roster}}
	if _net_sync != null:
		_net_sync.send_data_all_reliable({"message": NetCodes.message.STATE, "value": {"value": change_msg}})
	else:
		StateHandler.send_data(change_msg)
	_try_begin_match.call_deferred()

func handle_data(val) -> StateResponse:
	var msg = val.get("message")
	var value = val.get("value")
	if msg == NetCodes.Msg.INPUTS:
		process_input_by_id(value["id"], msg, value)
	elif msg == NetCodes.Msg.DISCRETE_INPUTS:
		print('discrete inputs found in the server')
		_client_discrete_input(value)
	elif msg == NetCodes.Msg.GAME_READY:
		_handle_ready_event(value)
	elif msg == NetCodes.state_message.PLAYER_DISCONNECT:
		var id = int(value.get("id", -1))
		if id != -1 and not player_to_remove.has(id):
			player_to_remove.append(id)
		_init_done_peers.erase(id)
		_ready_peers.erase(id)
		if _waiting_for_init:
			_try_begin_match()
		elif _waiting_for_game_ready:
			_check_all_game_ready()
		return StateResponse.rejected()
		
	elif msg == NetCodes.state_message.PLAYER_CONNECT:
		var id = value.get("id")
		var user_id= value.get("user_id")
		print("debug world server, player connecting the value contains: ", value)
		print("debug world server, player connecting the Roster with the key and the user id is: ", GameState.roster.keys().map(func(id): return {id: GameState.roster[id].get("user_id")}))
		for old_id in GameState.roster.keys():
			if GameState.roster[old_id].get("user_id") == user_id:
				GameState.roster[id] = GameState.roster[old_id]
				GameState.roster.erase(old_id)
				player_to_remove.erase(old_id)
				print("debug world server, player connecting found the player deleting the oold record and replacing with new id")
				var idx = controllers.find_custom(func(c): return c.id == GameState.roster[id].get("player_id"))
				if idx != -1:
					var controller = controllers[idx]
					controller.id = id
					if controller.player != null:
						controller.player.owner_peer_id = id
					GameState.roster[id]["player_id"] = id
					controller.reset()
				StateHandler.send_data_id_reliable(id, {"message": NetCodes.state_message.CHANGE_STATE, "value": {"state": NetCodes.States.WORLD, "state_data": GameState.roster}})
				_send_ingame_state_reliable_to(id)
				return StateResponse.success()
		return StateResponse.rejected("the player is not in the game")
	
	return StateResponse.success()

func process_input_by_id(peer_id: int, msg, cmd : Dictionary) -> void:
	var idx = controllers.find_custom(func(c): return c.id == peer_id)

	if idx == -1:
		print("the player does not exist with the id: ", idx)
		return
	var controller = controllers[idx]
	var inputs = cmd.get("inputs", []) as Array
	if inputs.is_empty():
		return
	
	#print("[server] player=", controller.id, " seqs=", inputs.map(func(i): return int(i.get("seq", -1)) if i is Dictionary else -1))
	#print("[server] player=", controller.id, " seqs=", inputs[0].get("seq"))
	#var start_index: int = max(0, inputs.size() - 8)
	#var last_eight_inputs: Array = inputs.slice(start_index, inputs.size())
	
	controller.input_buffer.push_input_batch(inputs)
	#var queue = controller.input_buffer._test_queue
	#print("the proccessed seq is: ", controller.input_buffer.last_processed_seq, " the test queue has: ",queue.map(func(i): return int(i.get("seq", -1)) if i is Dictionary else -1))


func process_input_dictionary(msg: int, value : Dictionary) -> void:
	var sender_id := multiplayer.get_remote_sender_id()
	var peer_id := sender_id if sender_id > 0 else int(value.get("id", -1))
	if msg == NetCodes.Msg.INIT_DONE:
		if _game and (_game.is_in_game() or not _waiting_for_init):
			var snap = _game.get_game_snapshot()
			snap["reset_gen"] = _reset_gen
			if peer_id > 0:
				_network_endpoint.rpc_id(peer_id, NetCodes.Rpc.INPUT_STREAM, NetCodes.Msg.GAME_BEGIN, snap)
				_send_ingame_state_reliable_to(peer_id)
		else:
			if peer_id > 0:
				_init_done_peers[peer_id] = true
			_try_begin_match()
	elif msg == NetCodes.Msg.GAME_READY:
		_handle_ready_event({"id": peer_id})

func _try_begin_match(force: bool = false) -> void:
	if not _waiting_for_init:
		return
	var needed := _human_count()
	if not force and _init_done_peers.size() < needed:
		return
	if force and _init_done_peers.is_empty():
		return
	_waiting_for_init = false
	_init_wait_elapsed = 0.0
	_peers_ready = 0
	if not _game.game_reset.is_connected(_on_game_reset):
		_game.game_reset.connect(_on_game_reset)
	_game.start_game(get_parent())
	LoadingUI.hide_loading()

# Bots never send INIT_DONE / GAME_READY, and disconnected peers shouldn't block startup.
func _human_count() -> int:
	var n := 0
	for k in GameState.roster.keys():
		var rec: Dictionary = GameState.roster[k]
		if bool(rec.get("is_bot", false)):
			continue
		if player_to_remove.has(int(k)):
			continue
		n += 1
	return maxi(1, n)


func get_node_track() -> Node3D:
	return

func _ready() -> void:
	# Step human players AFTER bots so snapshots reflect the completed physics tick
	process_physics_priority = 10
	SessionManager.register_state(self)
	_network_endpoint = get_parent()
	if GameState.is_dedicated_server():
		_is_also_player = false
	_net_sync = SessionManager.get_network_sync()
	if _net_sync != null:
		_net_sync.register_server_handlers(_on_input_bin, _on_ping_bin)
	Network.all_peers_left.connect(_on_all_peers_left)
	Network.peer_left.connect(_on_peer_left)

func _on_input_bin(sender_id: int, payload: PackedByteArray) -> void:
	var decoded := NetCodec.decode_input_batch(payload)
	if decoded.is_empty():
		return
	var inputs: Array = decoded.get("inputs", [])
	if inputs.is_empty():
		return
	process_input_by_id(sender_id, NetCodes.Msg.INPUTS, {"inputs": inputs})

func _on_ping_bin(sender_id: int, payload: PackedByteArray) -> void:
	var client_send_ms := NetCodec.decode_ping(payload)
	if client_send_ms < 0:
		return
	if _net_sync != null:
		var pong := NetCodec.encode_pong(client_send_ms, Time.get_ticks_msec(), _server_tick)
		_net_sync.send_pong_bin(sender_id, pong)

func _physics_process(delta: float) -> void:
	# Safety timeouts so a dropped/stalled peer can never trap the lobby without a countdown.
	if _waiting_for_init and not _init_done_peers.is_empty():
		_init_wait_elapsed += delta
		if _init_wait_elapsed >= INIT_DONE_TIMEOUT_SEC:
			print("[WorldServer] INIT_DONE timeout — starting match with ready peers: ", _init_done_peers.keys())
			_try_begin_match(true)
	if _waiting_for_game_ready and not _ready_peers.is_empty():
		_ready_wait_elapsed += delta
		if _ready_wait_elapsed >= READY_WAIT_TIMEOUT_SEC:
			print("[WorldServer] GAME_READY timeout — starting countdown with ready peers: ", _ready_peers.keys())
			_begin_countdown_now()

	if not can_process:
		return
	_server_tick += 1
	_simulate_remote_players(delta)
	if (_server_tick % SNAPSHOT_DIVISOR) == 0:
		_broadcast_snapshots()
	_sync_ingame_state(delta)

func _process(delta: float) -> void:
	if can_process:
		_simulate_remote_players_process(delta)

func _simulate_remote_players_process(delta) -> void:
	for controller in controllers:
		controller.process_tick(delta)

func _simulate_remote_players(delta) -> void:
	for controller in controllers:
		controller.physics_tick(delta)

func _broadcast_snapshots() -> void:
	if not can_process or _net_sync == null:
		return

	var ball_snap := {}
	if is_instance_valid(ball) and ball.has_method("get_snapshot"):
		ball_snap = ball.get_snapshot()

	var player_snaps := _get_snapshot()
	var payload := NetCodec.encode_snapshot(
		_server_tick,
		Time.get_ticks_msec(),
		_reset_gen,
		ball_snap,
		player_snaps
	)
	_net_sync.send_snapshot_bin_all(payload)

func _get_snapshot() -> Dictionary:
	var snapshots := {}
	for controller in controllers:
		if controller.player == null or not is_instance_valid(controller.player):
			continue
		snapshots[controller.id] = controller.get_snapshot()
	return snapshots

func _sync_ingame_state(delta: float) -> void:
	if _ingame_state == null or _net_sync == null:
		return
	var sig := [
		_ingame_state.current_phase,
		_ingame_state.blue_score,
		_ingame_state.red_score,
		_ingame_state.countdown_ms,
		_ingame_state.is_paused,
		_ingame_state.can_process,
		_ingame_state.goal_scored,
		_ingame_state.game_data.hash(),
	]
	if sig != _last_ingame_discrete_sig:
		_last_ingame_discrete_sig = sig
		_ingame_sync_accum = 0.0
		_send_ingame_state_reliable_all()
		return
	_ingame_sync_accum += delta
	if _ingame_sync_accum >= INGAME_SYNC_INTERVAL_SEC:
		_ingame_sync_accum = 0.0
		var snap: Dictionary = _ingame_state.get_snapshot()
		var light := {
			"time_left_ms": snap.get("time_left_ms", 0),
			"countdown_ms": snap.get("countdown_ms", 0),
		}
		var data := {"message": NetCodes.Msg.INGAME_STATE, "value": light}
		StateHandler.send_data(data)

func _send_ingame_state_reliable_all() -> void:
	if _ingame_state == null or _net_sync == null:
		return
	var val := {
		"message": NetCodes.message.STATE,
		"value": {"value": {"message": NetCodes.Msg.INGAME_STATE, "value": _ingame_state.get_snapshot()}},
	}
	_net_sync.send_data_all_reliable(val)

func _send_ingame_state_reliable_to(peer_id: int) -> void:
	if _ingame_state == null or _net_sync == null:
		return
	var val := {
		"message": NetCodes.message.STATE,
		"value": {"value": {"message": NetCodes.Msg.INGAME_STATE, "value": _ingame_state.get_snapshot()}},
	}
	_net_sync.send_data_id_reliable(peer_id, val)

func _client_discrete_input(d: Dictionary) -> void:
	var from_id = d.get("id")
	if d.get("grapple_toggle", false):
		print("World got grapple toggle from ", from_id)

	var c_id = ArrayUtils.find(controllers, from_id)
	if c_id == -1:
		return

	var controller = controllers[c_id]
	var player = controller.player
	if controller and player and player.has_method("apply_net_input"):
		if d.get("jump_pressed"):
			print("jumpring")
		player.apply_net_input(d)

func _client_discrete_input_logs(from_id: int, d: Dictionary) -> void:
	print("---- [_client_discrete_input] called ----")
	print("[LOG] from_id: ", from_id)
	print("[LOG] input dict: ", d)

	if d.get("grapple_toggle", false):
		print("[LOG] grapple_toggle == true")
		print("World got grapple toggle from ", from_id)
	else:
		print("[LOG] grapple_toggle == false or absent")

	var c_id = ArrayUtils.find(controllers, from_id)
	print("[LOG] ArrayUtils.find(controllers, from_id) -> c_id = ", c_id)

	if c_id == -1:
		print("[LOG] no controller found for from_id=", from_id, " — aborting")
		return   # no controller for this id — see guard note below

	var controller = controllers[c_id]
	print("[LOG] resolved controller: ", controller)

	var player = controller.player
	print("[LOG] controller.player: ", player)

	if controller and player.has_method("apply_net_input"):
		print("[LOG] player has apply_net_input — calling it now")
		player.apply_net_input(d)
		print("[LOG] apply_net_input call completed")
	else:
		print("[LOG] SKIPPED apply_net_input — controller null? ", controller == null, " | player has method? ", player.has_method("apply_net_input") if player else "player is null")

	print("---- [_client_discrete_input] end ----")


func _handle_ready_event(value) -> void:
	var peer_id := int(value.get("id", -1)) if value is Dictionary else -1
	if peer_id <= 0:
		peer_id = multiplayer.get_remote_sender_id()
	if peer_id > 0:
		_ready_peers[peer_id] = true
	_check_all_game_ready()

func _check_all_game_ready() -> void:
	if not _waiting_for_game_ready:
		return
	if _ready_peers.size() >= _human_count():
		_begin_countdown_now()

func _begin_countdown_now() -> void:
	if not _waiting_for_game_ready:
		return
	_waiting_for_game_ready = false
	_ready_wait_elapsed = 0.0
	_peers_ready = 0
	_game.start_countdown_server()
	can_process = true
	_last_ingame_discrete_sig.clear()
	_send_ingame_state_reliable_all()

func _player_controller_setup(rosters : Dictionary, ball : Node, joystick: Node, controllers) -> void:
	for k in rosters.keys():
		var entry := GameState.roster[k] as Dictionary
		var peer_id := int(k)
		var user_id = entry.get("user_id")
		var ppath: NodePath = entry.get("player_path", NodePath(""))
		var team = entry.get("team")
		var name = entry.get("name")
		if ppath.is_empty():
			print("Roster peer ", peer_id, " has EMPTY player_path")
			continue
		entry["player_id"] = peer_id
		var node := get_node_or_null(ppath)
		var is_bot := bool(entry.get("is_bot", false))
		if node != null and not is_bot:
			# Human players are stepped deterministically inside NodeController/LocalController
			node.externally_stepped = true
		if int(k) == multiplayer.get_unique_id():
			var player = get_node(ppath)
			var cam = get_node_or_null(ObjectPath.CAMERA) as Camera3D
			cam.init(node, joystick)
			var input_source = NodeUtils.init_input_source(self)
			input_source.move_stick = joystick
			input_source.process_physics_priority = -10
			cam.shoot_drag_cancelled.connect(input_source.suppress_next_shoot_release)
			var input_buffer = LocalInputBuffer.new(input_source)
			var world := get_node_or_null("/root/World")
			if world:
				input_buffer.world_node = world
			p_controller = LocalController.new(node, peer_id, name, team, cam, ball, joystick, input_buffer)
			p_controller.can_process = true
			controllers.append(p_controller)
		else:
			controllers.append(NodeController.new(node, peer_id, name, team, ball, SavedInputBuffer.new()))

		if node != null:
			_players[k] = node


func _on_peer_left(id : int) -> void:
	if not player_to_remove.has(id):
		player_to_remove.append(id)
	_init_done_peers.erase(id)
	_ready_peers.erase(id)
	if _waiting_for_init:
		_try_begin_match()
	elif _waiting_for_game_ready:
		_check_all_game_ready()

func _on_all_peers_left() -> void:
	print("all peers has lleft has been called in the world server")
	SessionManager.change_state(NetCodes.States.LOBBY)

func _on_game_end(game_end_data) -> void:
	await get_tree().create_timer(3).timeout
	_replication_manager.stop()
	_network_endpoint.rpc(NetCodes.Rpc.INPUT_STREAM, NetCodes.Msg.GAME_END, game_end_data)
	for player in player_to_remove:
		GameState.roster.erase(player)
		print("debug world server, game ended removed disconnected player from the session after which the pllayer to remove contains: ", player_to_remove)
	if _is_also_player:
		_client_game.end_game(game_end_data)
	else:
		SessionManager.change_state(NetCodes.States.LOBBY)

func _on_game_reset(game_data) -> void:
	# Increment reset generation so all clients clear interpolation buffers and snap cleanly.
	_reset_gen = (_reset_gen + 1) & 0xFFFF
	game_data["reset_gen"] = _reset_gen
	# Every reset (kickoff and after each goal) collects a fresh set of GAME_READYs.
	_peers_ready = 0
	_ready_peers.clear()
	_waiting_for_game_ready = true
	_ready_wait_elapsed = 0.0
	_network_endpoint.rpc(NetCodes.Rpc.INPUT_STREAM, NetCodes.Msg.GAME_BEGIN, game_data)
	if _is_also_player:
		_client_game.start_game(game_data)
		# The host never sends GAME_READY over the network, so count it here.
		_handle_ready_event({"id": multiplayer.get_unique_id()})

func _debug_data(roster: Dictionary, ingame: Node, ball_scene: Node, blue_spawns: Node, red_spawns: Node) -> void:
	print("--- BUILD DATA DEBUG ---")

	print("roster size =", roster.size(), " empty? ", roster.is_empty())

	print("ingame =", ingame, " valid? ", is_instance_valid(ingame))
	if is_instance_valid(ingame):
		print("state_path =", ingame.get_path(), " empty? ", ingame.get_path().is_empty())

	print("ball_scene =", ball_scene, " valid? ", is_instance_valid(ball_scene))
	if is_instance_valid(ball_scene):
		print("ball_path =", ball_scene.get_path(), " empty? ", ball_scene.get_path().is_empty())

	print("blue_spawns =", blue_spawns, " valid? ", is_instance_valid(blue_spawns))
	if is_instance_valid(blue_spawns):
		print("blue_path =", blue_spawns.get_path(), " empty? ", blue_spawns.get_path().is_empty())

	print("red_spawns =", red_spawns, " valid? ", is_instance_valid(red_spawns))
	if is_instance_valid(red_spawns):
		print("red_path =", red_spawns.get_path(), " empty? ", red_spawns.get_path().is_empty())

	print("--- END BUILD DATA DEBUG ---")


func _exit_tree():
	if _net_sync != null:
		_net_sync.clear_server_handlers()
	if broadcast_id != -1:
		TaskScheduler.cancel(broadcast_id)

func get_local_controller() -> LocalController:
	return p_controller

func _get_latest_input(inputs: Array) -> Dictionary:
	return inputs.reduce(func(a, b):
		if a.seq > b.seq:
			return a
		return b)
