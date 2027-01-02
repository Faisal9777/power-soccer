extends Node

signal server_started
signal server_found(server_info)
signal joined_server(network_sync)
signal peer_joined(id: int)
signal peer_left(id: int)
signal all_peers_left
signal connection_failed
signal server_disconnected

var _signals_hooked_server := false
var _signals_hooked_client := false

# TWO UDP SOCKETS (important)
var udp_broadcast := PacketPeerUDP.new()
var udp_discovery := PacketPeerUDP.new()

var is_host := false

const C = preload("res://scripts/shared/scene.gd")

# =========================
# HOST
# =========================

func disconnect_peer(id) -> void:
	multiplayer.multiplayer_peer.disconnect_peer(id)

const ENET_MAX_CHANNELS := 8
const ENET_PING_INTERVAL_MS := 250

func host(info: Dictionary) -> void:
	if multiplayer.multiplayer_peer is ENetMultiplayerPeer and multiplayer.is_server():
		server_started.emit()
		return
	var port := info.get("port", 0) as int
	var enet := ENetMultiplayerPeer.new()
	var err := enet.create_server(port, 16, ENET_MAX_CHANNELS)

	if err != OK:
		push_error("Host failed: %s" % err)
		return

	if enet.get_host() != null:
		enet.get_host().compress(ENetConnection.COMPRESS_RANGE_CODER)

	multiplayer.multiplayer_peer = enet

	if !_signals_hooked_server:
		multiplayer.peer_connected.connect(_on_peer_connected)
		print("server listening to the peer connected event")
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
		_signals_hooked_server = true
	# Start broadcasting

	is_host = true
	print("Server started on port ", port)
	server_started.emit()



# =========================
# JOIN
# =========================
func join(ip: String, port: int) -> void:
	if multiplayer.multiplayer_peer is ENetMultiplayerPeer:
		push_warning("Already connected/hosting.")
		return

	var enet := ENetMultiplayerPeer.new()
	print("creating client enet with the port: ", port)
	print("with the ip: ", ip)
	var err := enet.create_client(ip, port, ENET_MAX_CHANNELS)
	if err != OK:
		push_error("Join failed: %s" % err)
		return

	if enet.get_host() != null:
		enet.get_host().compress(ENetConnection.COMPRESS_RANGE_CODER)

	multiplayer.multiplayer_peer = enet
	if not multiplayer.connected_to_server.is_connected(_on_connection_successful):
		multiplayer.connected_to_server.connect(_on_connection_successful)
	if !_signals_hooked_client:
		multiplayer.connection_failed.connect(_on_connection_failed)
		multiplayer.server_disconnected.connect(_on_server_disconnected)
		_signals_hooked_client = true


# =========================
# DISCOVERY (CLIENT)
# =========================
func start_discovery() -> void:
	print("starting discovery2")
	var err := udp_discovery.bind(NetConfig.DISCOVERY_PORT)
	if err != OK:
		print("Discovery bind failed: %s" % err)
		return

	udp_discovery.set_broadcast_enabled(true)


func stop_discovery():
	udp_discovery.close()


func _poll_discovery():
	while udp_discovery.get_available_packet_count() > 0:
		var packet = udp_discovery.get_packet()
		var ip = udp_discovery.get_packet_ip()

		var parsed = JSON.parse_string(packet.get_string_from_utf8())

		# JSON.parse_string returns Variant (no .error)
		if typeof(parsed) != TYPE_DICTIONARY:
			continue

		# ❗ Prevent self-detection (important)
		if is_host:
			continue

		parsed["ip"] = ip
		server_found.emit(parsed)


# =========================
# PROCESS LOOP
# =========================
func _process(delta):
	if not is_host:
		_poll_discovery()


# =========================
# PEER EVENTS
# =========================
func _tune_enet_peer(peer_id: int) -> void:
	var mp := multiplayer.multiplayer_peer
	if mp is ENetMultiplayerPeer:
		var pkt_peer: ENetPacketPeer = (mp as ENetMultiplayerPeer).get_peer(peer_id)
		if pkt_peer != null:
			pkt_peer.ping_interval(ENET_PING_INTERVAL_MS)

func _on_peer_connected(id: int) -> void:
	print("a peer has connected with the id: ", id)
	if not multiplayer.is_server():
		return
	_tune_enet_peer(id)
	peer_joined.emit(id)


func _on_peer_disconnected(id: int) -> void:
	if not multiplayer.is_server():
		return

	peer_left.emit(id)

	if multiplayer.get_peers().size() == 0 and GameState.is_dedicated:
		all_peers_left.emit()



# =========================
# CONNECTION EVENTS
# =========================
func _on_connection_failed() -> void:
	print("connection failed")
	connection_failed.emit()


func _on_server_disconnected() -> void:
	print("server disconneted")
	server_disconnected.emit()

func _on_connection_successful() -> void:
	print("connection was successful")
	_tune_enet_peer(1)
	var sync = await SessionManager.create_network_sync()
	joined_server.emit(sync)


# =========================
# CLEANUP / QUIT
# =========================
func clear() -> void:
	print("cllear is called in the network.gd")
	close_connection()
	get_tree().change_scene_to_file(C.TITLE)


func close_connection() -> void:
	#stop_discovery()
	var peer := multiplayer.multiplayer_peer
	if peer != null and peer is ENetMultiplayerPeer:
		(peer as ENetMultiplayerPeer).close()

	multiplayer.multiplayer_peer = null
	is_host = false
