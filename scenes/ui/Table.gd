## res://scenes/ui/Table.gd
##
## Main gameplay screen displayed after connecting and joining a room.
##
## Responsibilities
## ─────────────────
## • Show room state: pot, community cards, current street, dealer.
## • Show per-player info (chips, current_bet, is_folded, whose turn it is).
## • Show this client's hole cards.
## • Show / hide the ActionPanel only during this player's turn.
## • Host-only admin panel: Start Hand, Force Restart, update Blinds.
## • Display showdown results in a scrollable text area.

extends Control

# ──────────────────────────────────────────────────────────────────────────────
# Node references  (must match Table.tscn)
# ──────────────────────────────────────────────────────────────────────────────

@onready var _state_label:       Label        = $RootVBox/TopBar/StateLabel
@onready var _pot_label:         Label        = $RootVBox/TopBar/PotLabel
@onready var _dealer_label:      Label        = $RootVBox/TopBar/DealerLabel

@onready var _community_label:   Label        = $RootVBox/Body/CenterPanel/CommunityLabel
@onready var _my_cards_label:    Label        = $RootVBox/Body/CenterPanel/MyCardsLabel
@onready var _action_panel:      Control      = $RootVBox/Body/CenterPanel/ActionPanel

@onready var _players_label:     Label        = $RootVBox/Body/PlayersPanel/PlayersLabel

@onready var _showdown_text:     Label        = $RootVBox/ShowdownBox/ShowdownText

# Host-only admin panel
@onready var _admin_panel:       VBoxContainer = $RootVBox/Body/AdminPanel
@onready var _start_hand_btn:    Button        = $RootVBox/Body/AdminPanel/StartHandBtn
@onready var _force_restart_btn: Button        = $RootVBox/Body/AdminPanel/ForceRestartBtn
@onready var _sb_edit:           LineEdit      = $RootVBox/Body/AdminPanel/BlindsRow/SBEdit
@onready var _bb_edit:           LineEdit      = $RootVBox/Body/AdminPanel/BlindsRow/BBEdit
@onready var _apply_blinds_btn:  Button        = $RootVBox/Body/AdminPanel/BlindsRow/ApplyBtn

@onready var _log_label:         Label         = $RootVBox/LogLabel

# ──────────────────────────────────────────────────────────────────────────────
# Lifecycle
# ──────────────────────────────────────────────────────────────────────────────

func _ready() -> void:
	# Only show admin panel on the host.
	_admin_panel.visible = multiplayer.is_server()

	# Hide action panel until it's this player's turn.
	_action_panel.visible = false

	# ── Connect GameManager signals ──
	GameManager.players_updated.connect(_refresh_players)
	GameManager.state_changed.connect(_on_state_changed)
	GameManager.action_changed.connect(_on_action_changed)
	GameManager.hole_cards_received.connect(_on_hole_cards_received)
	GameManager.table_updated.connect(_on_table_updated)
	GameManager.showdown_result_received.connect(_on_showdown_result)
	GameManager.log_message.connect(_on_log_message)

	# ── Connect ActionPanel signals ──
	(_action_panel as ActionPanel).fold_pressed.connect(_on_fold)
	(_action_panel as ActionPanel).call_pressed.connect(_on_call)
	(_action_panel as ActionPanel).raise_pressed.connect(_on_raise)

	# ── Admin buttons ──
	if multiplayer.is_server():
		_start_hand_btn.pressed.connect(GameManager.host_start_hand)
		_force_restart_btn.pressed.connect(GameManager.host_force_restart)
		_apply_blinds_btn.pressed.connect(_on_apply_blinds)
		_sb_edit.text = str(GameManager.small_blind)
		_bb_edit.text = str(GameManager.big_blind)

	# Force an initial refresh.
	_refresh_players()
	_on_state_changed(int(GameManager.state))
	_on_table_updated(GameManager.pot, GameManager.community_cards)

# ──────────────────────────────────────────────────────────────────────────────
# GameManager signal handlers
# ──────────────────────────────────────────────────────────────────────────────

func _on_state_changed(new_state: int) -> void:
	var names := ["WAITING", "PRE-FLOP", "FLOP", "TURN", "RIVER", "SHOWDOWN"]
	var idx    := clampi(new_state, 0, names.size() - 1)
	_state_label.text = "State: %s" % names[idx]

	# Hide action panel when there's no active hand.
	if new_state == GameManager.GameState.WAITING:
		_action_panel.visible = false

	# Enable/disable admin buttons.
	if multiplayer.is_server():
		_start_hand_btn.disabled    = (new_state != GameManager.GameState.WAITING)
		_force_restart_btn.disabled = (new_state == GameManager.GameState.WAITING)
		_apply_blinds_btn.disabled  = (new_state != GameManager.GameState.WAITING)


func _on_action_changed(action_pid: int, time_left: int) -> void:
	var my_id := multiplayer.get_unique_id()
	var is_my_turn := (action_pid == my_id) and (GameManager.state != GameManager.GameState.WAITING)

	(_action_panel as ActionPanel).set_timer(time_left)
	_action_panel.visible = is_my_turn

	if is_my_turn and GameManager.players.has(my_id):
		var me: Player = GameManager.players[my_id]
		var need: int  = maxi(0, GameManager.current_bet_to_match - me.current_bet)
		(_action_panel as ActionPanel).set_call_text(
			"Check" if need == 0 else "Call (%d)" % need
		)
		# Suggest minimum raise amount.
		var min_raise := GameManager.current_bet_to_match + maxi(1, GameManager.last_raise_size)
		(_action_panel as ActionPanel).set_min_raise(min_raise)


func _on_hole_cards_received(cards: Array) -> void:
	if cards.is_empty():
		_my_cards_label.text = "Your cards: —"
		return
	var parts: Array = []
	for c in cards:
		parts.append((c as Card).display())
	_my_cards_label.text = "Your cards: " + "  ".join(parts)


func _on_table_updated(p: int, community: Array) -> void:
	_pot_label.text = "Pot: %d" % p

	var dealer_name := ""
	if GameManager.players.has(GameManager.dealer_peer_id):
		dealer_name = (GameManager.players[GameManager.dealer_peer_id] as Player).player_name
	_dealer_label.text = "Dealer: %s" % (dealer_name if dealer_name else "—")

	if community.is_empty():
		_community_label.text = "Board: —"
	else:
		var parts: Array = []
		for c in community:
			parts.append((c as Card).display())
		_community_label.text = "Board: " + "  ".join(parts)


func _refresh_players() -> void:
	var lines: Array = []
	var my_id := multiplayer.get_unique_id()
	for pid in GameManager.players.keys():
		var p: Player = GameManager.players[pid]
		var tag := " ←" if pid == GameManager.action_peer_id else ""
		var me  := " (you)" if pid == my_id else ""
		var fold := " [FOLD]" if p.is_folded else ""
		lines.append("[%s%s] chips:%d  bet:%d%s%s" % [
			p.player_name, me, p.chips, p.current_bet, fold, tag
		])
	_players_label.text = "\n".join(lines) if not lines.is_empty() else "(no players)"


func _on_showdown_result(result: Dictionary) -> void:
	var lines: Array = ["=== SHOWDOWN ==="]
	for entry in result["players"]:
		var hole_parts: Array = []
		for d in entry["hole_cards"]:
			hole_parts.append(Card.from_dict(d).display())
		var best5_parts: Array = []
		for d in entry["best5"]:
			best5_parts.append(Card.from_dict(d).display())
		var won_str := " ★ WON %d chips" % entry["payout"] if entry["won"] else ""
		lines.append("%s: %s  →  %s  [%s]%s" % [
			str(entry["player_name"]),
			"  ".join(hole_parts),
			"  ".join(best5_parts),
			str(entry["category_str"]),
			won_str,
		])
	_showdown_text.text = "\n".join(lines)


func _on_log_message(msg: String) -> void:
	# Append to the log label (keep last 10 lines to avoid overflow).
	var current := _log_label.text
	var lines := current.split("\n")
	lines.append(msg)
	if lines.size() > 10:
		lines = lines.slice(lines.size() - 10)
	_log_label.text = "\n".join(lines)

# ──────────────────────────────────────────────────────────────────────────────
# Action panel callbacks  (send RPCs to host)
# ──────────────────────────────────────────────────────────────────────────────

func _on_fold() -> void:
	GameManager.request_fold.rpc_id(1)


func _on_call() -> void:
	GameManager.request_call_or_check.rpc_id(1)


func _on_raise(raise_to: int) -> void:
	GameManager.request_raise_to.rpc_id(1, raise_to)

# ──────────────────────────────────────────────────────────────────────────────
# Admin panel callbacks  (host-only)
# ──────────────────────────────────────────────────────────────────────────────

func _on_apply_blinds() -> void:
	var sb := int(_sb_edit.text) if _sb_edit.text.is_valid_int() else GameManager.small_blind
	var bb := int(_bb_edit.text) if _bb_edit.text.is_valid_int() else GameManager.big_blind
	GameManager.host_set_room_config(GameManager.default_buy_in, sb, bb)
