extends Node
class_name ServerSession

signal on_roster_updated
signal joined_server
signal server_found(info)

var _transport_method : IAnnounceTransport
var current_scene := 1 
var server_password: int  = 0
var _empty_shutdown_started = false
var peer_identities := {}
var banned_user_ids: Dictionary = {}
var current_state : Node
var scene_data = {}
var scene_after_server = ""
var server_info = {}
var lobby_id : String = ""
var is_cloud_session := true
var is_connected = false
var can_broadcast := false
var can_world_state_broadcast := true
var can_track_player := false
var sync : Node
const C = preload("res://scripts/shared/scene.gd")
const server_phase = {
	STARTING = "starting",
	RUNNING = "running",
	INGAME = "ingame",
	STOPPING = "stopping",
	STOPPED = "stopped",
	ERROR = "error"
}

func get_session_id() -> int:
	return multiplayer.get_unique_id()

func set_current_scene(scene : String):
	print("set current scene is called")
	#current_scene = scene

func change_state(state_info: int):
	current_state = null
	can_track_player = false
	server_info.state = state_info
	if state_info == NetCodes.States.LOBBY:
		toggle_broadcast(true)
		can_track_player = true
	elif state_info == NetCodes.States.SCOREBOARD:
		scene_data["next_scene"] = "Lobby"
	current_scene = state_info

func setup(transport_method, id, port, is_remote_session):
	_transport_method = transport_method
	lobby_id = id
	if lobby_id == "":
		push_error("Dedicated server setup missing lobby_id")
	server_info = {"id" : id, "port" : port}
	print("Dedicated server setup: lobby_id=", lobby_id, "port=", port)
	is_cloud_session = is_remote_session

func host(server_name, is_public, scene):
	scene_after_server = scene
	server_info["name"] = server_name
	server_info["is_lan"] = not is_cloud_session

	server_info["is_public"] = is_public
	server_password = randi_range(100000, 999999)

	Network.peer_left.connect(_on_peer_left)
	Network.all_peers_left.connect(_on_all_peers_left)
	Network.server_started.connect(_on_hosting_started)
	Network.host(server_info)

func toggle_scene_action(domain, event : int, value):
	var scene_data = {"id": multiplayer.get_unique_id(), "state": domain, "value" : value, "event" : event}
	handle_data(scene_data)

func handle_data(data):
	if data.has("is_debug"):
		GameState.is_debug = data["is_debug"]

	var msg = data["message"]
	var value = data.get("value")
	var action = value.get("action")
	if msg == NetCodes.message.SESSION:
		if action == NetCodes.session_message.REGISTER_PEER:
			_srv_register_player(value)
		if action == NetCodes.Msg.AUTH_REQUEST:
			_authenticate_password(value)
	else:
		StateHandler.handle_data(value.get("value"))

func send_data_id(target_id, value):
	var val = {"message" : NetCodes.message.STATE, "value" : {"value":value}}
	sync.send_data_id(target_id, val)

func send_data_id_reliable(target_id, value):
	var val = {"message" : NetCodes.message.STATE, "value" : {"value":value}}
	sync.send_data_id_reliable(target_id, val)

func send_data(value):
	var val = {"message" : NetCodes.message.STATE, "value" : {"value":value}}
	sync.send_data_all(val)

func disable_broadcast():
	can_broadcast = false

func toggle_broadcast(trigger):
	can_broadcast = trigger

func remove_player(user_id):
	await _notify_backend(user_id, NetCodes.backend.PLAYER_DISCONNECTED)

func toggle_world_state_broadcast(trigger):
	can_world_state_broadcast = trigger

func start_game() -> void:
	print("start game is called")
	#current_scene = C.WORLD

func manage_event(msg) -> void:
	print("manage event is called")
	#if current_scene == "World":
		#if msg == NetCodes.MatchAction.END:
			#SessionManager.change_state(NetCodes.States.LOBBY)

func _process(delta):
	return

func _broadcast():
	if can_broadcast:
		if current_scene == NetCodes.States.LOBBY:
			server_info["status"] = "%d/%d" % [
				GameState.get_players_connected(),
				GameState.get_lobby_size()
			]
		elif current_scene == NetCodes.States.WORLD:
			server_info["status"] = server_phase.INGAME

		server_info["lobby_size"] = GameState.get_lobby_size()
		server_info["players_connected"] = GameState.get_players_connected()
		server_info["current_state"] = StateHandler.current_scene
		server_info["id"] = lobby_id
		_transport_method.send(server_info)


func _on_hosting_started():
	can_broadcast = true
	is_connected = true
	sync = await SessionManager.create_network_sync()
	var timer = Timer.new()
	timer.wait_time = 2.0
	timer.autostart = true
	timer.timeout.connect(_broadcast)
	add_child(timer)
	SessionManager.change_state(NetCodes.States.LOBBY)


func _on_joined_server():
	joined_server.emit()

func _on_server_found(info):
	server_found.emit(info)

func _on_peer_left(id):
	var status = StateHandler.handle_data({"message" : NetCodes.state_message.PLAYER_DISCONNECT, "value" : {"id" : id}})
	if status.is_ok:
		print("debug server session, on peer left with the status that was sent from state is: ", status.body)
		var user_id = status.body.get("user_id")
		_notify_backend(int(user_id), NetCodes.backend.PLAYER_DISCONNECTED)

func _srv_register_player(payload: Dictionary):
	var id = payload.get("id", 0)
	var player_info = peer_identities.get(id, {})
	var actual_name = player_info.get("player_name", payload.get('name', "Unknown"))
	var tag = player_info.get("player_tag", "")

	var user_id = payload.get("user_id", 0)
	var session_token = payload.get("session_token", "")
	print("[register] incoming id=%s user_id=%s can_other_join=%s is_cloud_session=%s" % [id, user_id, is_cloud_session])

	
	var can_join = not banned_user_ids.has(user_id)
	print("[register] can_join=%s" % [can_join])

	var should_reject = (
		not can_join
		or (is_cloud_session and not await _notify_backend(user_id, NetCodes.backend.PLAYER_JOINED,session_token))
	)
	print("[register] should_reject=%s" % should_reject)
	if should_reject:
		print("[register] REJECTING id=%s" % id)
		Network.disconnect_peer(id)
		sync.send_data_id_reliable(id, NetCodes.session_message.REJECT, {"message": "Cannot join"})
		return

	var message = NetCodes.state_message.PLAYER_CONNECT
	var value = {"id" : id, "user_id" : user_id, "name": payload.get('name', "Unknown")}
	var status : StateResponse = StateHandler.handle_data({"message" : message,"value":value})
	var client_payload = {"action" : NetCodes.session_message.REJECT}
	if status.is_ok:
		client_payload = server_info.duplicate()
		client_payload["server_id"] = multiplayer.get_unique_id()
		client_payload["action"] = NetCodes.session_message.REGISTRATION_COMPLETE
		print("[register] sending REGISTRATION_COMPLETE to id=%s payload=%s" % [id, client_payload])
	else:
		print("debug server session, the state has rejected the connection so disconnecting...")
		_notify_backend(user_id, NetCodes.backend.PLAYER_DISCONNECTED)
		Network.disconnect_peer(id)
		sync.send_data_id_reliable(id, NetCodes.session_message.REJECT, {"message": status.message})

	sync.send_data_id_reliable(id, {"message":NetCodes.message.SESSION, "value":client_payload})
	print("[register] broadcast scheduled, roster size=%s" % GameState.roster.size())


func _verify_auth(user_id, session_token) -> bool:
	var res = await _transport_method.validate(user_id, session_token)
	print("the res from _verify_auth is: ", res)
	return res

func _notify_backend(user_id: int, message, session_token = "") -> bool:
	var body = JSON.stringify({
		"user_id": user_id,
		"server_id": server_info.get("id")
	})
	print("debug server sessioon, notifying backend with body: ", body)
	var res = await _transport_method.post(message, body, session_token) == HTTPClient.RESPONSE_OK
	print("the res from _notify_player_joined is: ", res)
	return res


func _get_all_ids() -> Array:
		return GameState.roster.keys()

func _authenticate_password(payload):
	var id = payload.get("id", 0)
	var password = payload.get("password", "")
	var session_token = payload.get("session_token", "")
	
	# 1. Password check if lobby is private (server_password != 0)
	if server_password != 0:
		var pass_int = 0
		if password is String:
			pass_int = password.to_int()
		else:
			pass_int = int(password)
		if pass_int != server_password:
			
			sync.send_data_id(id, NetCodes.Msg.AUTH_FAILED, {})
			return
		elif server_info["is_lan"] == true:
			sync.send_data_id(id, NetCodes.Msg.AUTH_OK, {})

			
	if server_info["is_lan"] != true :
		# 2. Session validation via Node.js
		var player_info = await _verify_token_with_backend(session_token)
		if player_info.is_empty():
			sync.send_data_id(id, NetCodes.Msg.AUTH_FAILED, {})
			return
			
		peer_identities[id] = player_info
		sync.send_data_id(id, NetCodes.Msg.AUTH_OK, {})

func _verify_token_with_backend(token: String) -> Dictionary:
	if token == "":
		return {}
		
	Config.load_config()
	var backend_url = Config.get_value("cloud_server_endpoint", "http://127.0.0.1:3000")
	var verify_url = backend_url + "/api/auth/verify"
	
	var http_client = HTTPRequest.new()
	add_child(http_client)
	
	var headers = [
		"Content-Type: application/json",
		"Authorization: Bearer " + token
	]
	
	var err = http_client.request(verify_url, headers, HTTPClient.METHOD_GET)
	if err != OK:
		http_client.queue_free()
		return {}
		
	var response = await http_client.request_completed
	http_client.queue_free()
	
	var response_code = response[1]
	var body = response[3]
	
	if response_code == 200:
		var json = JSON.new()
		if json.parse(body.get_string_from_utf8()) == OK:
			var data = json.data
			if data.has("player_tag"):
				return {
					"user_id": int(data["player_id"]),
					"player_tag": data["player_tag"],
					"player_name": data.get("player_name", "Player")
				}
	return {}

func _on_all_peers_left() -> void:
	if !GameState.is_dedicated_server():
		return

	# IMPORTANT:
	# Empty lobby should NOT be destroyed here.
	# Let the backend idle timeout handle it normally.
	if current_scene != NetCodes.States.WORLD:
		return

	print("All players left during game. Destroying dedicated match.")

	_empty_shutdown_started = true
	call_deferred("_shutdown_empty_game_server")

func _shutdown_empty_game_server() -> void:
	if !GameState.is_dedicated_server():
		return

	# Someone rejoined before shutdown.
	if multiplayer.get_peers().size() > 0:
		_empty_shutdown_started = false
		return

	# Stop heartbeat FIRST.
	disable_broadcast()

	print("No players remain in WORLD.")
	print("Stopping heartbeat and shutting down dedicated game.")

	# Remove server from backend immediately.
	if _transport_method != null and _transport_method.has_method("unregister"):
		await _transport_method.unregister(server_info.get("id", ""))

	# Destroy dedicated server process.
	get_tree().quit()
