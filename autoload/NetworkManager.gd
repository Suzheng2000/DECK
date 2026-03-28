## res://autoload/NetworkManager.gd
##
## Singleton that manages both LAN (ENet) and Internet (WebRTC) connections.
##
## LAN mode  — backed by ENetMultiplayerPeer; host calls host_lan(), clients call join_lan().
## WebRTC mode — backed by WebRTCMultiplayerPeer with a star topology (all clients connect
##               to the host, never directly to each other).  Signaling is handled manually
##               via copy-paste in the WebRTCHandshakePanel UI.
##
## Disconnect handling: when a peer leaves, GameManager.on_player_disconnected() is called
## so the game can auto-fold or clean up that player's state.

extends Node

# ──────────────────────────────────────────────────────────────────────────────
# Signals
# ──────────────────────────────────────────────────────────────────────────────

## Emitted whenever the connection status changes (info string for UI display).
signal connection_status_changed(msg: String)

# ──────────────────────────────────────────────────────────────────────────────
# Constants
# ──────────────────────────────────────────────────────────────────────────────

const DEFAULT_PORT  := 7350
const MAX_CLIENTS   := 9   # up to 10 players total (host + 9 clients)

# ──────────────────────────────────────────────────────────────────────────────
# Internal state
# ──────────────────────────────────────────────────────────────────────────────

var _enet_peer:   ENetMultiplayerPeer   = null
var _webrtc_peer: WebRTCMultiplayerPeer = null

## WebRTC: host stores one WebRTCPeerConnection per remote peer_id.
var _rtc_connections: Dictionary = {}   # peer_id (int) -> WebRTCPeerConnection

## WebRTC: locally-generated ICE candidates pending retrieval.
##   host: keyed by remote peer_id
##   client: stored flat in _my_candidates
var _host_pending_candidates: Dictionary = {}  # peer_id -> Array[Dictionary]
var _my_candidates: Array = []                 # client's own ICE candidates

## WebRTC: locally-generated SDP (set after session_description_created fires).
##   host: keyed by remote peer_id
##   client: single entry
var _host_sdps:  Dictionary = {}   # peer_id -> {"type":str,"sdp":str}
var _client_sdp: Dictionary = {}   # {"type":str,"sdp":str}

## WebRTC: counter for assigning peer IDs to new clients (host assigns 2, 3, 4 …).
var _next_webrtc_id: int = 2


# ──────────────────────────────────────────────────────────────────────────────
# Lifecycle
# ──────────────────────────────────────────────────────────────────────────────

func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.connection_failed.connect(_on_connection_failed)


## Poll WebRTC connections during the signaling phase so the ICE/SDP state
## machine advances.  After the multiplayer peer is assigned to the engine,
## polling happens automatically; this covers the interim period.
func _process(_delta: float) -> void:
	if _webrtc_peer != null:
		_webrtc_peer.poll()


# ──────────────────────────────────────────────────────────────────────────────
# Multiplayer callbacks
# ──────────────────────────────────────────────────────────────────────────────

func _on_peer_connected(id: int) -> void:
	_log("Peer connected: %d" % id)


func _on_peer_disconnected(id: int) -> void:
	_log("Peer disconnected: %d" % id)
	# Notify GameManager so it can fold the player and clean up state.
	GameManager.on_player_disconnected(id)


func _on_connected_to_server() -> void:
	_log("Connected to server (peer id = %d)" % multiplayer.get_unique_id())


func _on_server_disconnected() -> void:
	_log("Server disconnected")


func _on_connection_failed() -> void:
	_log("Connection failed")


# ──────────────────────────────────────────────────────────────────────────────
# LAN (ENet)
# ──────────────────────────────────────────────────────────────────────────────

## Start a LAN server on `port`.  Sets this peer as the multiplayer authority (id=1).
func host_lan(port: int = DEFAULT_PORT) -> void:
	_enet_peer = ENetMultiplayerPeer.new()
	var err := _enet_peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		_log("host_lan: ENet create_server failed (error %d)" % err)
		return
	multiplayer.multiplayer_peer = _enet_peer
	_log("LAN server started on port %d" % port)


## Connect to a LAN server at `address:port`.
func join_lan(address: String, port: int = DEFAULT_PORT) -> void:
	_enet_peer = ENetMultiplayerPeer.new()
	var err := _enet_peer.create_client(address, port)
	if err != OK:
		_log("join_lan: ENet create_client failed (error %d)" % err)
		return
	multiplayer.multiplayer_peer = _enet_peer
	_log("Connecting to %s:%d …" % [address, port])


# ──────────────────────────────────────────────────────────────────────────────
# WebRTC — host side
# ──────────────────────────────────────────────────────────────────────────────

## Initialise the WebRTC multiplayer peer as a server (host).
## Must be called before any host_prepare_new_peer() calls.
func host_webrtc() -> void:
	_webrtc_peer  = WebRTCMultiplayerPeer.new()
	_next_webrtc_id = 2
	var err := _webrtc_peer.create_server()
	if err != OK:
		_log("host_webrtc: create_server failed (error %d)" % err)
		return
	multiplayer.multiplayer_peer = _webrtc_peer
	_log("WebRTC server ready — waiting for peers to signal")


## Allocate a slot for a new remote peer.
## Returns the assigned peer_id (include this in the offer so the client knows its ID).
## After calling this, poll host_get_offer_json() until it returns a non-empty string.
func host_prepare_new_peer() -> int:
	if _webrtc_peer == null:
		_log("host_prepare_new_peer: WebRTC not initialised — call host_webrtc() first")
		return -1

	var pid: int = _next_webrtc_id
	_next_webrtc_id += 1

	_host_pending_candidates[pid] = []
	_host_sdps.erase(pid)

	var conn := WebRTCPeerConnection.new()
	conn.initialize(_rtc_config())
	_rtc_connections[pid] = conn

	# Capture pid for the closures below (GDScript closures capture by reference,
	# so use a local variable to freeze the value).
	var captured_pid := pid

	conn.session_description_created.connect(
		func(type: String, sdp: String) -> void:
			_on_host_sdp_created(captured_pid, type, sdp)
	)
	conn.ice_candidate_created.connect(
		func(media: String, idx: int, candidate: String) -> void:
			_on_host_ice_created(captured_pid, media, idx, candidate)
	)

	_webrtc_peer.add_peer(conn, pid)
	conn.create_offer()
	_log("Prepared WebRTC slot for peer %d" % pid)
	return pid


func _on_host_sdp_created(pid: int, type: String, sdp: String) -> void:
	var conn: WebRTCPeerConnection = _rtc_connections[pid]
	conn.set_local_description(type, sdp)
	# Include the assigned peer_id so the client can configure itself.
	_host_sdps[pid] = {"type": type, "sdp": sdp, "peer_id": pid}
	_log("Host SDP (%s) ready for peer %d" % [type, pid])


func _on_host_ice_created(pid: int, media: String, idx: int, candidate: String) -> void:
	if not _host_pending_candidates.has(pid):
		_host_pending_candidates[pid] = []
	(_host_pending_candidates[pid] as Array).append(
		{"media": media, "idx": idx, "candidate": candidate}
	)


## Returns the offer JSON string for `peer_id`, or "" if not yet ready.
## The JSON contains {"type","sdp","peer_id"} — share this with the remote client.
func host_get_offer_json(peer_id: int) -> String:
	if not _host_sdps.has(peer_id):
		return ""
	return JSON.stringify(_host_sdps[peer_id])


## Apply the answer JSON received from the remote client.
func host_set_answer_json(peer_id: int, answer_json: String) -> void:
	if not _rtc_connections.has(peer_id):
		_log("host_set_answer_json: unknown peer %d" % peer_id)
		return
	var d = JSON.parse_string(answer_json)
	if d == null or not d is Dictionary:
		_log("host_set_answer_json: invalid JSON")
		return
	(_rtc_connections[peer_id] as WebRTCPeerConnection).set_remote_description(
		"answer", str(d.get("sdp", ""))
	)


## Consume and return pending ICE candidates for `peer_id` as a JSON array string.
## Call this repeatedly and share with the remote client until the connection is up.
func host_get_pending_candidates_json(peer_id: int) -> String:
	if not _host_pending_candidates.has(peer_id):
		return "[]"
	var out := JSON.stringify(_host_pending_candidates[peer_id])
	_host_pending_candidates[peer_id] = []
	return out


## Apply remote ICE candidates received from the client (JSON array string).
func host_add_remote_candidates_json(peer_id: int, candidates_json: String) -> void:
	if not _rtc_connections.has(peer_id):
		return
	var arr = JSON.parse_string(candidates_json)
	if arr == null or not arr is Array:
		return
	var conn: WebRTCPeerConnection = _rtc_connections[peer_id]
	for c in arr:
		conn.add_ice_candidate(str(c["media"]), int(c["idx"]), str(c["candidate"]))


# ──────────────────────────────────────────────────────────────────────────────
# WebRTC — client side
# ──────────────────────────────────────────────────────────────────────────────

## Apply the offer JSON received from the host.
## This also initialises the WebRTC client peer using the peer_id embedded in the offer.
## After this call, poll client_get_answer_json() until it returns a non-empty string.
func client_set_offer_json(offer_json: String) -> void:
	var d = JSON.parse_string(offer_json)
	if d == null or not d is Dictionary:
		_log("client_set_offer_json: invalid JSON")
		return

	var assigned_id: int = int(d.get("peer_id", 2))

	# Initialise the WebRTC multiplayer peer as a client with the assigned ID.
	_webrtc_peer = WebRTCMultiplayerPeer.new()
	var err := _webrtc_peer.create_client(assigned_id)
	if err != OK:
		_log("client_set_offer_json: create_client failed (error %d)" % err)
		return
	multiplayer.multiplayer_peer = _webrtc_peer

	# Create the peer connection to the host (always peer_id = 1).
	var conn := WebRTCPeerConnection.new()
	conn.initialize(_rtc_config())
	_my_candidates.clear()
	_client_sdp = {}

	conn.session_description_created.connect(
		func(type: String, sdp: String) -> void:
			_on_client_sdp_created(type, sdp)
	)
	conn.ice_candidate_created.connect(
		func(media: String, idx: int, candidate: String) -> void:
			_my_candidates.append({"media": media, "idx": idx, "candidate": candidate})
	)

	_webrtc_peer.add_peer(conn, 1)   # host is always peer 1
	_rtc_connections[1] = conn

	# Setting the remote offer triggers the answer creation via session_description_created.
	conn.set_remote_description("offer", str(d.get("sdp", "")))
	_log("Client applied offer; generating answer for peer %d" % assigned_id)


func _on_client_sdp_created(type: String, sdp: String) -> void:
	var conn: WebRTCPeerConnection = _rtc_connections[1]
	conn.set_local_description(type, sdp)
	_client_sdp = {"type": type, "sdp": sdp}
	_log("Client SDP (%s) ready" % type)


## Returns the client's answer JSON string, or "" if not yet generated.
func client_get_answer_json() -> String:
	if _client_sdp.is_empty():
		return ""
	return JSON.stringify(_client_sdp)


## Consume and return the client's pending ICE candidates as a JSON array string.
func client_get_pending_candidates_json() -> String:
	var out := JSON.stringify(_my_candidates)
	_my_candidates.clear()
	return out


## Apply remote ICE candidates received from the host (JSON array string).
func client_add_remote_candidates_json(candidates_json: String) -> void:
	if not _rtc_connections.has(1):
		return
	var arr = JSON.parse_string(candidates_json)
	if arr == null or not arr is Array:
		return
	var conn: WebRTCPeerConnection = _rtc_connections[1]
	for c in arr:
		conn.add_ice_candidate(str(c["media"]), int(c["idx"]), str(c["candidate"]))


# ──────────────────────────────────────────────────────────────────────────────
# Utilities
# ──────────────────────────────────────────────────────────────────────────────

## Close all connections and reset to a clean state.
func disconnect_all() -> void:
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	_enet_peer   = null
	_webrtc_peer = null
	_rtc_connections.clear()
	_host_pending_candidates.clear()
	_host_sdps.clear()
	_my_candidates.clear()
	_client_sdp = {}
	_log("Disconnected from all peers")


## Returns a basic WebRTC configuration dictionary.
## For LAN play this can remain empty.
## For internet play, add STUN/TURN servers, for example:
##   return {
##     "iceServers": [{"urls": ["stun:stun.l.google.com:19302"]}]
##   }
## TODO: populate with your STUN/TURN credentials before shipping.
func _rtc_config() -> Dictionary:
	return {}


func _log(msg: String) -> void:
	print("[NetworkManager] " + msg)
	emit_signal("connection_status_changed", msg)
