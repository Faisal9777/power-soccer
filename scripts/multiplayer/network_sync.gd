extends Node

var session
var can_send := true

# Direct high-frequency binary gameplay callbacks (bypass Dictionary/StateHandler overhead)
var _server_input_cb: Callable = Callable()
var _server_ping_cb: Callable = Callable()
var _client_snapshot_cb: Callable = Callable()
var _client_pong_cb: Callable = Callable()

func setup(_session):
	session = _session

func register_server_handlers(input_cb: Callable, ping_cb: Callable) -> void:
	_server_input_cb = input_cb
	_server_ping_cb = ping_cb

func clear_server_handlers() -> void:
	_server_input_cb = Callable()
	_server_ping_cb = Callable()

func register_client_handlers(snapshot_cb: Callable, pong_cb: Callable) -> void:
	_client_snapshot_cb = snapshot_cb
	_client_pong_cb = pong_cb

func clear_client_handlers() -> void:
	_client_snapshot_cb = Callable()
	_client_pong_cb = Callable()

# Channel 1: Client -> Server unreliable binary input batches
func send_input_bin(payload: PackedByteArray) -> void:
	if multiplayer.multiplayer_peer == null or multiplayer.is_server():
		return
	_rpc_input_bin.rpc_id(1, payload)

@rpc("any_peer", "call_remote", "unreliable", 1)
func _rpc_input_bin(payload: PackedByteArray) -> void:
	if not multiplayer.is_server():
		return
	if _server_input_cb.is_valid():
		_server_input_cb.call(multiplayer.get_remote_sender_id(), payload)

# Channel 2: Server -> Clients unreliable binary world snapshots
func send_snapshot_bin_all(payload: PackedByteArray) -> void:
	if multiplayer.multiplayer_peer == null or not multiplayer.is_server():
		return
	_rpc_snapshot_bin.rpc(payload)

func send_snapshot_bin_id(peer_id: int, payload: PackedByteArray) -> void:
	if multiplayer.multiplayer_peer == null or not multiplayer.is_server():
		return
	_rpc_snapshot_bin.rpc_id(peer_id, payload)

@rpc("authority", "call_remote", "unreliable", 2)
func _rpc_snapshot_bin(payload: PackedByteArray) -> void:
	if _client_snapshot_cb.is_valid():
		_client_snapshot_cb.call(payload)

# Channel 3: Clock synchronization ping/pong
func send_ping_bin(payload: PackedByteArray) -> void:
	if multiplayer.multiplayer_peer == null or multiplayer.is_server():
		return
	_rpc_ping_bin.rpc_id(1, payload)

@rpc("any_peer", "call_remote", "unreliable", 3)
func _rpc_ping_bin(payload: PackedByteArray) -> void:
	if not multiplayer.is_server():
		return
	if _server_ping_cb.is_valid():
		_server_ping_cb.call(multiplayer.get_remote_sender_id(), payload)

func send_pong_bin(peer_id: int, payload: PackedByteArray) -> void:
	if multiplayer.multiplayer_peer == null or not multiplayer.is_server():
		return
	_rpc_pong_bin.rpc_id(peer_id, payload)

@rpc("authority", "call_remote", "unreliable", 3)
func _rpc_pong_bin(payload: PackedByteArray) -> void:
	if _client_pong_cb.is_valid():
		_client_pong_cb.call(payload)

func send_data_id(id, data):
	debug(data)
	#if not multiplayer.is_server() and Input.is_action_pressed("debug"):
		#data["debug"] = Input.is_action_pressed("debug")
		#print("send data id client debug------------------------------------------------------------------------------------------------------------")
		#var value1 = data.get("value")
		#if value1 != null:
			#var value2 = value1.get("value")
			#if value2 != null:
				#var value3 = value2.get("value")
				#if value3.get("debug") != null and value3.get("debug"):
					#print("send data id client debug------------------------------------------------------------------------------------------------------------")
		
	process_data.rpc_id(id, data)

func send_data_id_reliable(id, data):
	debug(data)
	#if not multiplayer.is_server() and Input.is_action_pressed("debug"):
		#data["debug"] = Input.is_action_pressed("debug")
		#print("send data id client debug------------------------------------------------------------------------------------------------------------")
		#var value1 = data.get("value")
		#if value1 != null:
			#var value2 = value1.get("value")
			#if value2 != null:
				#var value3 = value2.get("value")
				#if value3.get("debug") != null and value3.get("debug"):
					#print("send data id client debug------------------------------------------------------------------------------------------------------------")
		
	process_data_reliable.rpc_id(id, data)

#func send_data_id(id, data):
	#if not multiplayer.is_server():
		#var value1 = data.get("value")
		#if value1 != null:
			#var value2 = value1.get("value")
			#if value2 != null:
				#var value3 = value2.get("value")
				#if value3.get("debug") != null and value3.get("debug"):
					#print("send data id client debug------------------------------------------------------------------------------------------------------------")
					#can_send = false
					#process_data.rpc_id(id, data)
	#if can_send:
		#process_data.rpc_id(id, data)

func send_data_all(data):
	debug(data)
	rpc("process_data", data)

func send_data_all_reliable(data):
	debug(data)
	rpc("process_data_reliable", data)

func debug(data):
	if not multiplayer.is_server():
		data["is_debug"] = Input.is_action_pressed("debug")
		#if Input.is_action_pressed("debug"):
			#print("nwtwork sync, the debug is true")

@rpc("any_peer", "unreliable")
func process_data(data):
	#if multiplayer.is_server() and data.get("debug"):
		#print("process_data server debug???????????????????????????????????????????????????????????????????????????????????????????????")
		#var value1 = data.get("value")
		#if value1 != null:
			#var value2 = value1.get("value")
			#if value2 != null:
				#var value3 = value2.get("value")
				#if value3.get("debug") != null and value3.get("debug"):
					#print("process_data server debug???????????????????????????????????????????????????????????????????????????????????????????????")
	if session:
		session.handle_data(data)

@rpc("any_peer")
func process_data_reliable(data):
	#if multiplayer.is_server() and data.get("debug"):
		#print("process_data server debug???????????????????????????????????????????????????????????????????????????????????????????????")
		#var value1 = data.get("value")
		#if value1 != null:
			#var value2 = value1.get("value")
			#if value2 != null:
				#var value3 = value2.get("value")
				#if value3.get("debug") != null and value3.get("debug"):
					#print("process_data server debug???????????????????????????????????????????????????????????????????????????????????????????????")
	if session:
		session.handle_data(data)
