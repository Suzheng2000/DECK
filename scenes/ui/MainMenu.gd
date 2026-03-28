## res://scenes/ui/MainMenu.gd
##
## Entry-point UI.  Handles:
##   • Player name and buy-in configuration
##   • LAN: host creates a server / client joins an existing server
##   • WebRTC: shows the WebRTCHandshakePanel for manual signaling

extends Control

# ──────────────────────────────────────────────────────────────────────────────
# Node references  (must match MainMenu.tscn)
# ──────────────────────────────────────────────────────────────────────────────

@onready var _player_name_edit: LineEdit = $VBox/ConfigBox/NameRow/PlayerNameEdit
@onready var _buy_in_edit:      LineEdit = $VBox/ConfigBox/BuyInRow/BuyInEdit
@onready var _sb_edit:          LineEdit = $VBox/ConfigBox/SBRow/SBEdit
@onready var _bb_edit:          LineEdit = $VBox/ConfigBox/BBRow/BBEdit

@onready var _ip_edit:          LineEdit = $VBox/LanBox/IpRow/IpEdit
@onready var _port_edit:        LineEdit = $VBox/LanBox/IpRow/PortEdit
@onready var _create_lan_btn:   Button   = $VBox/LanBox/LanBtns/CreateLanBtn
@onready var _join_lan_btn:     Button   = $VBox/LanBox/LanBtns/JoinLanBtn

@onready var _webrtc_toggle:    Button   = $VBox/WebRTCToggleBtn
@onready var _webrtc_panel:     Control  = $VBox/WebRTCPanel

@onready var _status_label:     Label    = $VBox/StatusLabel

# ──────────────────────────────────────────────────────────────────────────────
# Lifecycle
# ──────────────────────────────────────────────────────────────────────────────

func _ready() -> void:
	# Default values
	_player_name_edit.text = "Player"
	_buy_in_edit.text      = "1000"
	_sb_edit.text          = "10"
	_bb_edit.text          = "20"
	_ip_edit.text          = "127.0.0.1"
	_port_edit.text        = "7350"

	_webrtc_panel.visible  = false

	_create_lan_btn.pressed.connect(_on_create_lan)
	_join_lan_btn.pressed.connect(_on_join_lan)
	_webrtc_toggle.pressed.connect(_on_webrtc_toggle)

	NetworkManager.connection_status_changed.connect(_on_status_changed)

# ──────────────────────────────────────────────────────────────────────────────
# LAN — host
# ──────────────────────────────────────────────────────────────────────────────

func _on_create_lan() -> void:
	var pname   := _player_name_edit.text.strip_edges()
	if pname.is_empty():
		pname = "Host"

	var port    := int(_port_edit.text) if _port_edit.text.is_valid_int() else 7350
	var buy_in  := int(_buy_in_edit.text)  if _buy_in_edit.text.is_valid_int()  else 1000
	var sb      := int(_sb_edit.text)      if _sb_edit.text.is_valid_int()      else 10
	var bb      := int(_bb_edit.text)      if _bb_edit.text.is_valid_int()      else 20

	NetworkManager.host_lan(port)
	GameManager.host_register_player(pname)
	GameManager.host_set_room_config(buy_in, sb, bb)

	_go_to_table()

# ──────────────────────────────────────────────────────────────────────────────
# LAN — client
# ──────────────────────────────────────────────────────────────────────────────

func _on_join_lan() -> void:
	var pname := _player_name_edit.text.strip_edges()
	if pname.is_empty():
		pname = "Client"

	var ip   := _ip_edit.text.strip_edges()
	var port := int(_port_edit.text) if _port_edit.text.is_valid_int() else 7350

	NetworkManager.join_lan(ip, port)

	# Wait for the connection before sending request_join and switching scene.
	multiplayer.connected_to_server.connect(
		func() -> void: _on_client_connected(pname),
		CONNECT_ONE_SHOT
	)
	multiplayer.connection_failed.connect(
		func() -> void: _status_label.text = "Connection failed — check IP / port",
		CONNECT_ONE_SHOT
	)
	_status_label.text = "Connecting to %s:%d …" % [ip, port]

# ──────────────────────────────────────────────────────────────────────────────
# Client connected callback
# ──────────────────────────────────────────────────────────────────────────────

func _on_client_connected(pname: String) -> void:
	# Join the room on the host.
	GameManager.request_join.rpc_id(1, pname)
	_go_to_table()

# ──────────────────────────────────────────────────────────────────────────────
# WebRTC toggle
# ──────────────────────────────────────────────────────────────────────────────

func _on_webrtc_toggle() -> void:
	_webrtc_panel.visible = not _webrtc_panel.visible
	_webrtc_toggle.text = ("Hide WebRTC Panel" if _webrtc_panel.visible
						   else "Show WebRTC Panel")

# ──────────────────────────────────────────────────────────────────────────────
# Scene transition
# ──────────────────────────────────────────────────────────────────────────────

func _go_to_table() -> void:
	get_tree().change_scene_to_file("res://scenes/ui/Table.tscn")

# ──────────────────────────────────────────────────────────────────────────────
# Status feedback
# ──────────────────────────────────────────────────────────────────────────────

func _on_status_changed(msg: String) -> void:
	_status_label.text = msg
