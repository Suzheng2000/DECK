## res://scenes/ui/widgets/WebRTCHandshakePanel.gd
##
## Manual WebRTC signaling panel.  Supports both host and client modes.
##
## HOST FLOW
## ─────────
## 1. Click "Host Mode".
## 2. Click "Prepare New Peer" — a peer slot is allocated and an offer is generated.
## 3. Once the Offer box is populated, copy it and send it to the remote client
##    (e.g. via chat, email, or shared clipboard).
## 4. Paste the client's answer into the Answer box and click "Set Answer".
## 5. Click "Copy My Candidates" (repeat until empty) and send to the client.
## 6. Paste the client's candidates into "Remote Candidates" and click "Add".
## 7. The connection should complete; the client auto-joins the room.
##
## CLIENT FLOW
## ───────────
## 1. Click "Client Mode".
## 2. Paste the host's offer into the Offer box and click "Set Offer".
##    (The answer is generated automatically.)
## 3. Click "Copy My Answer" and send it to the host.
## 4. Click "Copy My Candidates" (repeat) and send to the host.
## 5. Paste the host's candidates into "Remote Candidates" and click "Add".

extends Control
class_name WebRTCHandshakePanel

# ──────────────────────────────────────────────────────────────────────────────
# Node references  (must match WebRTCHandshakePanel.tscn)
# ──────────────────────────────────────────────────────────────────────────────

@onready var _host_mode_btn:   Button   = $VBox/ModeBtns/HostModeBtn
@onready var _client_mode_btn: Button   = $VBox/ModeBtns/ClientModeBtn
@onready var _status_label:    Label    = $VBox/StatusLabel
@onready var _host_panel:      VBoxContainer = $VBox/HostPanel
@onready var _client_panel:    VBoxContainer = $VBox/ClientPanel

# Host panel widgets
@onready var _prepare_btn:        Button   = $VBox/HostPanel/PrepareBtn
@onready var _peer_id_label:      Label    = $VBox/HostPanel/PeerIdLabel
@onready var _offer_out:          TextEdit = $VBox/HostPanel/OfferOut
@onready var _copy_offer_btn:     Button   = $VBox/HostPanel/CopyOfferBtn
@onready var _answer_in:          TextEdit = $VBox/HostPanel/AnswerIn
@onready var _set_answer_btn:     Button   = $VBox/HostPanel/SetAnswerBtn
@onready var _copy_host_cands:    Button   = $VBox/HostPanel/CopyMyCandidatesBtn
@onready var _remote_cands_host:  TextEdit = $VBox/HostPanel/RemoteCandidatesIn
@onready var _add_remote_host:    Button   = $VBox/HostPanel/AddRemoteCandidatesBtn

# Client panel widgets
@onready var _offer_in:           TextEdit = $VBox/ClientPanel/OfferIn
@onready var _set_offer_btn:      Button   = $VBox/ClientPanel/SetOfferBtn
@onready var _copy_answer_btn:    Button   = $VBox/ClientPanel/CopyAnswerBtn
@onready var _copy_client_cands:  Button   = $VBox/ClientPanel/CopyMyCandidatesBtn
@onready var _remote_cands_cli:   TextEdit = $VBox/ClientPanel/RemoteCandidatesIn
@onready var _add_remote_cli:     Button   = $VBox/ClientPanel/AddRemoteCandidatesBtn

# ──────────────────────────────────────────────────────────────────────────────
# Internal state
# ──────────────────────────────────────────────────────────────────────────────

var _current_peer_id: int = -1
var _is_host_mode: bool   = false


func _ready() -> void:
	_host_panel.visible   = false
	_client_panel.visible = false

	_host_mode_btn.pressed.connect(_enter_host_mode)
	_client_mode_btn.pressed.connect(_enter_client_mode)

	# Host panel signals
	_prepare_btn.pressed.connect(_on_prepare_pressed)
	_copy_offer_btn.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(_offer_out.text)
		_status("Offer copied to clipboard")
	)
	_set_answer_btn.pressed.connect(_on_set_answer_pressed)
	_copy_host_cands.pressed.connect(_on_copy_host_candidates_pressed)
	_add_remote_host.pressed.connect(_on_add_remote_host_pressed)

	# Client panel signals
	_set_offer_btn.pressed.connect(_on_set_offer_pressed)
	_copy_answer_btn.pressed.connect(_on_copy_answer_pressed)
	_copy_client_cands.pressed.connect(_on_copy_client_candidates_pressed)
	_add_remote_cli.pressed.connect(_on_add_remote_cli_pressed)


# ──────────────────────────────────────────────────────────────────────────────
# Mode selection
# ──────────────────────────────────────────────────────────────────────────────

func _enter_host_mode() -> void:
	_is_host_mode = true
	NetworkManager.host_webrtc()
	_host_panel.visible   = true
	_client_panel.visible = false
	_status("WebRTC server ready — click 'Prepare New Peer' for each client")


func _enter_client_mode() -> void:
	_is_host_mode = false
	_host_panel.visible   = false
	_client_panel.visible = true
	_status("Client mode — paste the host's offer below")

# ──────────────────────────────────────────────────────────────────────────────
# Host actions
# ──────────────────────────────────────────────────────────────────────────────

func _on_prepare_pressed() -> void:
	_current_peer_id = NetworkManager.host_prepare_new_peer()
	_peer_id_label.text = "Peer slot: %d" % _current_peer_id
	_offer_out.text = ""
	_status("Slot prepared — waiting for offer SDP to be generated…")
	# Poll until the offer is ready.
	_start_offer_poll()


var _offer_poll_timer: Timer = null

func _start_offer_poll() -> void:
	if _offer_poll_timer != null:
		_offer_poll_timer.queue_free()
	_offer_poll_timer = Timer.new()
	_offer_poll_timer.wait_time = 0.25
	_offer_poll_timer.one_shot  = false
	add_child(_offer_poll_timer)
	_offer_poll_timer.timeout.connect(_poll_for_offer)
	_offer_poll_timer.start()


func _poll_for_offer() -> void:
	var json := NetworkManager.host_get_offer_json(_current_peer_id)
	if json.is_empty():
		return
	_offer_out.text = json
	_status("Offer ready — copy it and send to the client")
	_offer_poll_timer.stop()
	_offer_poll_timer.queue_free()
	_offer_poll_timer = null


func _on_set_answer_pressed() -> void:
	var ans := _answer_in.text.strip_edges()
	if ans.is_empty():
		_status("Paste the client answer first")
		return
	NetworkManager.host_set_answer_json(_current_peer_id, ans)
	_status("Answer applied — exchange ICE candidates now")


func _on_copy_host_candidates_pressed() -> void:
	var json := NetworkManager.host_get_pending_candidates_json(_current_peer_id)
	DisplayServer.clipboard_set(json)
	_status("Host candidates copied (%s)" % json)


func _on_add_remote_host_pressed() -> void:
	var txt := _remote_cands_host.text.strip_edges()
	if txt.is_empty():
		_status("Paste remote candidates first")
		return
	NetworkManager.host_add_remote_candidates_json(_current_peer_id, txt)
	_remote_cands_host.text = ""
	_status("Remote candidates applied")

# ──────────────────────────────────────────────────────────────────────────────
# Client actions
# ──────────────────────────────────────────────────────────────────────────────

func _on_set_offer_pressed() -> void:
	var offer := _offer_in.text.strip_edges()
	if offer.is_empty():
		_status("Paste the host offer first")
		return
	NetworkManager.client_set_offer_json(offer)
	_status("Offer applied — generating answer…")
	_start_answer_poll()


var _answer_poll_timer: Timer = null

func _start_answer_poll() -> void:
	if _answer_poll_timer != null:
		_answer_poll_timer.queue_free()
	_answer_poll_timer = Timer.new()
	_answer_poll_timer.wait_time = 0.25
	_answer_poll_timer.one_shot  = false
	add_child(_answer_poll_timer)
	_answer_poll_timer.timeout.connect(_poll_for_answer)
	_answer_poll_timer.start()


func _poll_for_answer() -> void:
	var json := NetworkManager.client_get_answer_json()
	if json.is_empty():
		return
	_status("Answer ready — copy it and send to the host")
	_answer_poll_timer.stop()
	_answer_poll_timer.queue_free()
	_answer_poll_timer = null


func _on_copy_answer_pressed() -> void:
	var json := NetworkManager.client_get_answer_json()
	if json.is_empty():
		_status("Answer not ready yet — wait a moment")
		return
	DisplayServer.clipboard_set(json)
	_status("Answer copied to clipboard")


func _on_copy_client_candidates_pressed() -> void:
	var json := NetworkManager.client_get_pending_candidates_json()
	DisplayServer.clipboard_set(json)
	_status("Client candidates copied (%s)" % json)


func _on_add_remote_cli_pressed() -> void:
	var txt := _remote_cands_cli.text.strip_edges()
	if txt.is_empty():
		_status("Paste remote candidates first")
		return
	NetworkManager.client_add_remote_candidates_json(txt)
	_remote_cands_cli.text = ""
	_status("Remote candidates applied")

# ──────────────────────────────────────────────────────────────────────────────
# Helpers
# ──────────────────────────────────────────────────────────────────────────────

func _status(msg: String) -> void:
	_status_label.text = msg
	print("[WebRTCPanel] " + msg)
