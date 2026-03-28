## res://autoload/GameManager.gd
##
## Host-authoritative game manager for Texas Hold'em.
##
## Architecture overview
## ─────────────────────
## • This node lives in every peer's scene tree as an autoload singleton.
## • ALL game logic runs exclusively on the host (peer_id == 1).
## • Clients send action *requests* via RPC; the host validates and applies them.
## • Public state (players, pot, community cards, action pointer) is broadcast to
##   clients after every change so their UI stays in sync.
## • Hole cards are NEVER broadcast to all peers; the host sends each player's
##   two cards directly to that peer via rpc_id().
##
## RPC naming conventions
## ──────────────────────
##   request_*          client → host  (@rpc "any_peer")
##   rpc_sync_*  /  rpc_*   host → clients  (@rpc "authority")

extends Node

# ══════════════════════════════════════════════════════════════════════════════
# Enums
# ══════════════════════════════════════════════════════════════════════════════

enum GameState {
	WAITING   = 0,
	PRE_FLOP  = 1,
	FLOP      = 2,
	TURN      = 3,
	RIVER     = 4,
	SHOWDOWN  = 5,
}

# ══════════════════════════════════════════════════════════════════════════════
# Signals
# ══════════════════════════════════════════════════════════════════════════════

## Emitted whenever the public player list changes.
signal players_updated()

## Emitted whenever the hand state changes.
signal state_changed(new_state: int)

## Emitted on every tick of the action countdown and when the active player changes.
signal action_changed(action_peer_id: int, time_left: int)

## Emitted when this local peer receives its private hole cards.
signal hole_cards_received(cards: Array)

## Emitted when pot / community cards update.
signal table_updated(pot: int, community_cards: Array)

## Emitted when a showdown result is received (host broadcast).
signal showdown_result_received(result: Dictionary)

## General info/debug messages for the UI log.
signal log_message(msg: String)

# ══════════════════════════════════════════════════════════════════════════════
# Room configuration
# ══════════════════════════════════════════════════════════════════════════════

var default_buy_in: int = 1000
var small_blind:    int = 10
var big_blind:      int = 20

# ══════════════════════════════════════════════════════════════════════════════
# Shared public state  (synced to all peers)
# ══════════════════════════════════════════════════════════════════════════════

## Current hand state.
var state: GameState = GameState.WAITING

## All players in the room.  Key = peer_id (int), Value = Player.
## On the host this is the authoritative copy; on clients it is a display copy
## kept up-to-date by rpc_sync_players().
var players: Dictionary = {}

## Community cards visible to everyone.  Stored as Card objects on the host;
## client copies are rebuilt from dict arrays via rpc_sync_table().
var community_cards: Array = []

## Total chips in the pot.
var pot: int = 0

## Peer ID of the current dealer.
var dealer_peer_id: int = 0

## Peer ID of the player whose turn it currently is (0 = nobody).
var action_peer_id: int = 0

## The bet amount that every active player must match this street.
var current_bet_to_match: int = 0

## Most recent showdown result (populated after each showdown).
var last_showdown_result: Dictionary = {}

# ══════════════════════════════════════════════════════════════════════════════
# Host-only private state
# ══════════════════════════════════════════════════════════════════════════════

## Hole cards per player.  NEVER broadcast wholesale; sent per-peer via rpc_id.
## peer_id (int) -> Array[Card]  (exactly 2 elements after the deal)
var host_hole_cards: Dictionary = {}

## Total chips each player has contributed to the pot *this hand* (for side pots).
## peer_id (int) -> int
var contributions: Dictionary = {}

## Size of the most recent raise (used for minimum-raise enforcement).
var last_raise_size: int = 0

## Ordered list of peer IDs that still need to act in the current betting street.
## Rebuilt at the start of each street; cleared entry-by-entry as players act.
var _needs_to_act: Array = []

## The active deck for the current hand (host-only).
var _deck: Deck = null

## Countdown timer (host-only); ticks once per second.
var _action_timer: Timer = null

# ══════════════════════════════════════════════════════════════════════════════
# Per-client private state
# ══════════════════════════════════════════════════════════════════════════════

## This peer's own hole cards.  Set via rpc_receive_hole_cards(); cleared on
## rpc_clear_hole_cards() and at the start of every new hand on the host.
var my_hole_cards: Array = []

## Seconds remaining on the current action countdown (updated via rpc_sync_action_state).
var action_time_left: int = 0

# ══════════════════════════════════════════════════════════════════════════════
# Lifecycle
# ══════════════════════════════════════════════════════════════════════════════

func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


func _on_peer_connected(id: int) -> void:
	_log("Peer connected: %d" % id)


func _on_peer_disconnected(id: int) -> void:
	_log("Peer disconnected: %d" % id)


func _on_connected_to_server() -> void:
	_log("Connected to server as peer %d" % multiplayer.get_unique_id())


func _on_server_disconnected() -> void:
	_log("Server disconnected; returning to WAITING")
	_set_state(GameState.WAITING)


# ══════════════════════════════════════════════════════════════════════════════
# Disconnect handling  (called by NetworkManager)
# ══════════════════════════════════════════════════════════════════════════════

## Called by NetworkManager when a peer disconnects.
## If a hand is in progress the player is automatically folded.
func on_player_disconnected(peer_id: int) -> void:
	if not multiplayer.is_server():
		return
	if not players.has(peer_id):
		return

	_log("Player %d disconnected; auto-folding" % peer_id)

	if state != GameState.WAITING:
		var p: Player = players[peer_id]
		if not p.is_folded:
			_apply_fold(peer_id)          # removes from _needs_to_act
			if action_peer_id == peer_id:
				_advance_action_after_move()

	players.erase(peer_id)
	_broadcast_players()

# ══════════════════════════════════════════════════════════════════════════════
# Room configuration
# ══════════════════════════════════════════════════════════════════════════════

## Host-only: update room config.  Only allowed while in WAITING state.
func host_set_room_config(buy_in: int, sb: int, bb: int) -> void:
	if not multiplayer.is_server():
		return
	if state != GameState.WAITING:
		_log("Cannot change config during an active hand")
		return
	default_buy_in = buy_in
	small_blind    = sb
	big_blind      = bb
	last_raise_size = bb
	rpc_sync_room_config.rpc(buy_in, sb, bb)
	_log("Room config updated: buy_in=%d  sb=%d  bb=%d" % [buy_in, sb, bb])


@rpc("authority", "reliable")
func rpc_sync_room_config(buy_in: int, sb: int, bb: int) -> void:
	default_buy_in  = buy_in
	small_blind     = sb
	big_blind       = bb
	_log("Room config synced: buy_in=%d  sb=%d  bb=%d" % [buy_in, sb, bb])

# ══════════════════════════════════════════════════════════════════════════════
# Player management
# ══════════════════════════════════════════════════════════════════════════════

## Client → host: request to join the room.
@rpc("any_peer", "reliable")
func request_join(pname: String) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	if players.has(sender):
		_log("Duplicate join from peer %d" % sender)
		return
	if players.size() >= 10:
		_log("Room full; rejecting peer %d" % sender)
		return

	var p := Player.new(sender, pname, default_buy_in)
	players[sender] = p
	_log("Player joined: '%s'  (peer %d)" % [pname, sender])

	# Send current room config to the new joiner.
	rpc_sync_room_config.rpc_id(sender, default_buy_in, small_blind, big_blind)
	_broadcast_players()


## Host-only: register the host itself as a player (called locally, not via RPC).
func host_register_player(pname: String) -> void:
	if not multiplayer.is_server():
		return
	var p := Player.new(1, pname, default_buy_in)
	players[1] = p
	_log("Host registered: '%s'" % pname)
	_broadcast_players()


## Broadcast the public player list to everyone (host-only).
func _broadcast_players() -> void:
	if not multiplayer.is_server():
		return
	var data: Array = []
	for pid in players.keys():
		data.append((players[pid] as Player).to_dict())
	rpc_sync_players.rpc(data)
	# Update the host's own UI.
	emit_signal("players_updated")


## Host → all clients: sync the public player list.
@rpc("authority", "reliable")
func rpc_sync_players(data: Array) -> void:
	# Rebuild the local dict from the received array.
	# We intentionally do NOT overwrite existing Player objects for peers that are
	# already known (to preserve any local state), but we update all public fields.
	for d in data:
		var pid: int = int(d["id"])
		if not players.has(pid):
			players[pid] = Player.new(pid, str(d["player_name"]), int(d["chips"]))
		(players[pid] as Player).apply_dict(d)
	emit_signal("players_updated")

# ══════════════════════════════════════════════════════════════════════════════
# State helpers
# ══════════════════════════════════════════════════════════════════════════════

func _set_state(new_state: GameState) -> void:
	state = new_state
	emit_signal("state_changed", int(new_state))


@rpc("authority", "reliable")
func rpc_set_state(new_state: int) -> void:
	_set_state(new_state as GameState)

# ══════════════════════════════════════════════════════════════════════════════
# Table broadcast
# ══════════════════════════════════════════════════════════════════════════════

## Broadcast the public table state (pot, community cards, game state, action pointer).
func host_broadcast_public_table() -> void:
	if not multiplayer.is_server():
		return
	var cards_data: Array = []
	for c in community_cards:
		cards_data.append((c as Card).to_dict())
	rpc_sync_table.rpc(pot, cards_data, int(state),
					   dealer_peer_id, action_peer_id, current_bet_to_match)
	# Update the host's own UI immediately.
	emit_signal("table_updated", pot, community_cards)


@rpc("authority", "reliable")
func rpc_sync_table(p: int, cards_data: Array, s: int,
					d_pid: int, a_pid: int, cbtm: int) -> void:
	pot                  = p
	dealer_peer_id       = d_pid
	action_peer_id       = a_pid
	current_bet_to_match = cbtm
	_set_state(s as GameState)

	community_cards.clear()
	for d in cards_data:
		community_cards.append(Card.from_dict(d))

	emit_signal("table_updated", pot, community_cards)

# ══════════════════════════════════════════════════════════════════════════════
# Action countdown timer  (host-only)
# ══════════════════════════════════════════════════════════════════════════════

## Create the Timer node lazily (only when actually needed on the host).
func _ensure_action_timer() -> void:
	if _action_timer != null:
		return
	_action_timer = Timer.new()
	_action_timer.one_shot    = false
	_action_timer.wait_time   = 1.0
	add_child(_action_timer)
	_action_timer.timeout.connect(_on_action_timer_tick)


func _on_action_timer_tick() -> void:
	if not multiplayer.is_server():
		return
	if state == GameState.WAITING or action_peer_id == 0:
		return

	action_time_left -= 1
	rpc_sync_action_state.rpc(action_peer_id, action_time_left)
	emit_signal("action_changed", action_peer_id, action_time_left)

	if action_time_left <= 0:
		_log("Action timeout for peer %d — auto-folding" % action_peer_id)
		_apply_fold(action_peer_id)
		_advance_action_after_move()


## Host → all clients: update action pointer and countdown display.
@rpc("authority", "reliable")
func rpc_sync_action_state(pid: int, time_left: int) -> void:
	action_peer_id   = pid
	action_time_left = time_left
	emit_signal("action_changed", pid, time_left)


## Start (or restart) the action clock for `start_pid`.
## Initialises _needs_to_act with all players who still need to act this street,
## starting from `start_pid` and going clockwise.
func _start_betting_round(start_pid: int) -> void:
	var order := _hand_order()
	var start_idx := order.find(start_pid)
	if start_idx == -1:
		start_idx = 0

	_needs_to_act.clear()
	var n := order.size()
	for i in range(n):
		var pid: int = order[(start_idx + i) % n]
		if not players.has(pid):
			continue
		var p: Player = players[pid]
		if not p.is_folded and p.chips > 0:
			_needs_to_act.append(pid)

	if _needs_to_act.is_empty():
		# Everyone is all-in; run out the board without betting.
		_end_betting_round_and_advance_street()
		return

	action_peer_id   = _needs_to_act[0]
	action_time_left = 30

	_ensure_action_timer()
	if _action_timer.is_stopped():
		_action_timer.start()

	rpc_sync_action_state.rpc(action_peer_id, action_time_left)
	emit_signal("action_changed", action_peer_id, action_time_left)


func _stop_action_timer() -> void:
	if _action_timer != null and not _action_timer.is_stopped():
		_action_timer.stop()
	action_peer_id   = 0
	action_time_left = 0

# ══════════════════════════════════════════════════════════════════════════════
# Hand ordering helpers
# ══════════════════════════════════════════════════════════════════════════════

## Returns all peer IDs sorted ascending (acts as the clockwise seat order).
func _hand_order() -> Array:
	var ids: Array = players.keys()
	ids.sort()
	return ids


## Index of dealer_peer_id in `order` (returns 0 if not found).
func _dealer_index_in_order(order: Array) -> int:
	var idx := order.find(dealer_peer_id)
	return maxi(0, idx)


## Return the peer ID that follows `pid` in `order` (wraps around).
func _next_in_order(order: Array, pid: int) -> int:
	var idx := order.find(pid)
	if idx == -1:
		return order[0]
	return order[(idx + 1) % order.size()]


## Rotate the dealer button to the next eligible player.
func _rotate_dealer() -> void:
	var order := _hand_order()
	if order.is_empty():
		return
	if dealer_peer_id == 0 or not order.has(dealer_peer_id):
		dealer_peer_id = order[0]
		return
	dealer_peer_id = _next_in_order(order, dealer_peer_id)

# ══════════════════════════════════════════════════════════════════════════════
# Start hand  (host-only)
# ══════════════════════════════════════════════════════════════════════════════

## Begin a new hand.  Must be in WAITING state with >= 2 players.
func host_start_hand() -> void:
	if not multiplayer.is_server():
		return
	if state != GameState.WAITING:
		_log("Cannot start hand: not in WAITING state")
		return
	if players.size() < 2:
		_log("Cannot start hand: need at least 2 players")
		return

	_log("─── Starting new hand ───")
	_rotate_dealer()

	# ── Reset per-hand state ──
	community_cards.clear()
	pot              = 0
	contributions.clear()
	current_bet_to_match = 0
	last_raise_size  = big_blind
	host_hole_cards.clear()
	_needs_to_act.clear()

	for pid in players.keys():
		var p: Player = players[pid]
		p.current_bet = 0
		p.is_folded   = false

	# Clear hole cards on all clients.
	rpc_clear_hole_cards.rpc()
	my_hole_cards.clear()

	# ── Shuffle and deal ──
	_deck = Deck.new()
	_deck.shuffle()

	_set_state(GameState.PRE_FLOP)
	rpc_set_state.rpc(int(GameState.PRE_FLOP))

	_deal_hole_cards_private()

	# ── Post blinds ──
	var order := _hand_order()
	var d_idx := _dealer_index_in_order(order)
	var n     := order.size()

	var sb_pid:  int
	var bb_pid:  int
	## UTG = "Under The Gun" — the first player to act pre-flop (sits left of BB).
	var utg_pid: int

	if n == 2:
		# Heads-up rules: dealer = SB, other = BB, dealer acts first pre-flop.
		sb_pid  = order[d_idx]
		bb_pid  = order[(d_idx + 1) % n]
		utg_pid = order[d_idx]
	else:
		sb_pid  = order[(d_idx + 1) % n]
		bb_pid  = order[(d_idx + 2) % n]
		utg_pid = order[(d_idx + 3) % n]

	_post_blind(sb_pid, small_blind)
	_post_blind(bb_pid, big_blind)

	current_bet_to_match = big_blind
	last_raise_size      = big_blind

	_broadcast_players()
	host_broadcast_public_table()

	# ── Start pre-flop betting from UTG ──
	_start_betting_round(utg_pid)


## Apply a forced blind bet for `pid` (does not consume their action turn).
func _post_blind(pid: int, amount: int) -> void:
	var p: Player = players[pid]
	var pay: int  = mini(amount, p.chips)
	p.chips       -= pay
	p.current_bet += pay
	contributions[pid] = contributions.get(pid, 0) + pay
	pot += pay
	_log("  %s posts blind %d" % [p.player_name, pay])

# ══════════════════════════════════════════════════════════════════════════════
# Private hole-card deal  (host-only)
# ══════════════════════════════════════════════════════════════════════════════

func _deal_hole_cards_private() -> void:
	for pid in players.keys():
		var c1 := _deck.draw_one()
		var c2 := _deck.draw_one()
		if c1 == null or c2 == null:
			push_error("Deck exhausted while dealing hole cards!")
			return
		host_hole_cards[pid] = [c1, c2]

		if pid == 1:
			# Host sends its own cards directly (no RPC needed).
			my_hole_cards = [c1, c2]
			emit_signal("hole_cards_received", my_hole_cards)
		else:
			# Send only to the specific peer — no other peer sees this.
			rpc_receive_hole_cards.rpc_id(pid, c1.to_dict(), c2.to_dict())


## Host → specific client: deliver this player's hole cards privately.
@rpc("authority", "reliable")
func rpc_receive_hole_cards(card1_dict: Dictionary, card2_dict: Dictionary) -> void:
	my_hole_cards = [Card.from_dict(card1_dict), Card.from_dict(card2_dict)]
	emit_signal("hole_cards_received", my_hole_cards)


## Host → all clients: clear hole cards (called at the start of every hand).
@rpc("authority", "reliable")
func rpc_clear_hole_cards() -> void:
	my_hole_cards.clear()
	emit_signal("hole_cards_received", [])

# ══════════════════════════════════════════════════════════════════════════════
# Client action RPCs  (client → host)
# ══════════════════════════════════════════════════════════════════════════════

@rpc("any_peer", "reliable")
func request_fold() -> void:
	if not multiplayer.is_server():
		return
	# get_remote_sender_id() returns 0 when the host calls an RPC on itself;
	# in that case treat the sender as the host (peer id 1).
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0:
		sender = 1
	if sender != action_peer_id:
		_log("Ignoring fold from peer %d (expected %d)" % [sender, action_peer_id])
		return
	_apply_fold(sender)
	_advance_action_after_move()


@rpc("any_peer", "reliable")
func request_call_or_check() -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0:
		sender = 1
	if sender != action_peer_id:
		return
	_apply_call(sender)
	_advance_action_after_move()


## `raise_to_total` is the total amount this player's current_bet should reach.
@rpc("any_peer", "reliable")
func request_raise_to(raise_to_total: int) -> void:
	if not multiplayer.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0:
		sender = 1
	if sender != action_peer_id:
		return
	_apply_raise_to(sender, raise_to_total)
	_advance_action_after_move()

# ══════════════════════════════════════════════════════════════════════════════
# Action application  (host-only)
# ══════════════════════════════════════════════════════════════════════════════

func _apply_fold(pid: int) -> void:
	(players[pid] as Player).is_folded = true
	_needs_to_act.erase(pid)
	_log("  Peer %d folds" % pid)


func _apply_call(pid: int) -> void:
	var p: Player = players[pid]
	var need: int = maxi(0, current_bet_to_match - p.current_bet)
	var pay:  int = mini(need, p.chips)
	p.chips       -= pay
	p.current_bet += pay
	contributions[pid] = contributions.get(pid, 0) + pay
	pot += pay
	_needs_to_act.erase(pid)
	_log("  Peer %d %s  (paid %d, total bet %d)" % [
		pid, ("checks" if need == 0 else "calls"), pay, p.current_bet])


func _apply_raise_to(pid: int, raise_to_total: int) -> void:
	var p: Player = players[pid]

	# Enforce minimum raise (new bet must be at least last_raise_size above the current match).
	var min_raise: int = current_bet_to_match + maxi(1, last_raise_size)
	raise_to_total = maxi(raise_to_total, min_raise)

	# Cap at this player's total chips (all-in).
	var max_raise: int = p.current_bet + p.chips
	raise_to_total = mini(raise_to_total, max_raise)

	var need: int = maxi(0, raise_to_total - p.current_bet)
	var pay:  int = mini(need, p.chips)
	p.chips       -= pay
	p.current_bet += pay
	contributions[pid] = contributions.get(pid, 0) + pay
	pot += pay

	# Only update the match amount if this player actually raised above the current max.
	if p.current_bet > current_bet_to_match:
		last_raise_size      = p.current_bet - current_bet_to_match
		current_bet_to_match = p.current_bet

	# A raise forces all OTHER active players to re-act.
	# Rebuild _needs_to_act with players after the raiser, in clockwise order.
	var order := _hand_order()
	var raiser_idx := order.find(pid)
	_needs_to_act.clear()
	for i in range(1, order.size()):
		var candidate: int = order[(raiser_idx + i) % order.size()]
		if not players.has(candidate):
			continue
		var cp: Player = players[candidate]
		if not cp.is_folded and cp.chips > 0:
			_needs_to_act.append(candidate)

	_log("  Peer %d raises to %d  (last_raise_size=%d)" % [pid, p.current_bet, last_raise_size])

# ══════════════════════════════════════════════════════════════════════════════
# Action advancement  (host-only)
# ══════════════════════════════════════════════════════════════════════════════

## Returns peer IDs of all players who have NOT folded this hand.
func _active_contenders() -> Array:
	var ids: Array = []
	for pid in players.keys():
		if not (players[pid] as Player).is_folded:
			ids.append(pid)
	ids.sort()
	return ids


## Called after every player action to advance the game.
func _advance_action_after_move() -> void:
	_broadcast_players()
	host_broadcast_public_table()

	var contenders := _active_contenders()

	# Only one player left — they win without showdown.
	if contenders.size() <= 1:
		_award_to_last_player()
		return

	# Betting round complete — move to the next street.
	if _needs_to_act.is_empty():
		_end_betting_round_and_advance_street()
		return

	# Point to the next player who needs to act.
	action_peer_id   = _needs_to_act[0]
	action_time_left = 30
	rpc_sync_action_state.rpc(action_peer_id, action_time_left)
	emit_signal("action_changed", action_peer_id, action_time_left)


## Award the entire pot to the sole remaining player (everyone else folded).
func _award_to_last_player() -> void:
	var contenders := _active_contenders()
	if contenders.size() != 1:
		return
	var winner: int = contenders[0]
	(players[winner] as Player).chips += pot
	_log("Peer %d wins pot of %d (last player standing)" % [winner, pot])
	pot = 0
	_stop_action_timer()
	_set_state(GameState.WAITING)
	rpc_set_state.rpc(int(GameState.WAITING))
	_broadcast_players()
	host_broadcast_public_table()


## Reset per-street bet tracking (called between streets, not between hands).
func _reset_bets_for_new_street() -> void:
	for pid in players.keys():
		(players[pid] as Player).current_bet = 0
	current_bet_to_match = 0


## Advance to the next street (or showdown) after a betting round completes.
func _end_betting_round_and_advance_street() -> void:
	_reset_bets_for_new_street()

	match state:
		GameState.PRE_FLOP:
			var drawn := _deck.draw_many(3)
			community_cards.append_array(drawn)
			_set_state(GameState.FLOP)
		GameState.FLOP:
			community_cards.append(_deck.draw_one())
			_set_state(GameState.TURN)
		GameState.TURN:
			community_cards.append(_deck.draw_one())
			_set_state(GameState.RIVER)
		GameState.RIVER:
			_set_state(GameState.SHOWDOWN)
		_:
			pass

	rpc_set_state.rpc(int(state))
	host_broadcast_public_table()

	if state == GameState.SHOWDOWN:
		_resolve_showdown()
		return

	# Find the first active (non-folded) player left of the dealer.
	var order  := _hand_order()
	var d_idx  := _dealer_index_in_order(order)
	var n      := order.size()
	var first_pid: int = 0

	for i in range(1, n + 1):
		var candidate: int = order[(d_idx + i) % n]
		if players.has(candidate) and not (players[candidate] as Player).is_folded:
			first_pid = candidate
			break

	if first_pid == 0:
		# Somehow no active player found; go straight to showdown.
		_resolve_showdown()
		return

	_start_betting_round(first_pid)

# ══════════════════════════════════════════════════════════════════════════════
# Showdown  (host-only)
# ══════════════════════════════════════════════════════════════════════════════

func _resolve_showdown() -> void:
	if not multiplayer.is_server():
		return

	_stop_action_timer()

	var contenders := _active_contenders()
	if contenders.size() <= 1:
		_award_to_last_player()
		return

	_log("─── Showdown ───")

	# Evaluate each contender's best 5-card hand.
	var hand_results: Dictionary = {}   # pid -> evaluate result dict
	for pid in contenders:
		if not host_hole_cards.has(pid):
			continue
		var hole: Array = host_hole_cards[pid]
		var cards7: Array = []
		cards7.append_array(hole)
		cards7.append_array(community_cards)
		if cards7.size() >= 5:
			hand_results[pid] = HandEvaluator.evaluate_best_of_7(cards7)

	# Build side pots from per-player contributions.
	var side_pots := SidePot.build_side_pots(contributions, contenders)

	var order      := _hand_order()
	var dealer_idx := _dealer_index_in_order(order)

	# Accumulate payouts across all side pots.
	var total_payouts: Dictionary = {}   # pid -> chips to award

	for sp in side_pots:
		var amount:    int   = int(sp["amount"])
		var elig_ids:  Array = sp["eligible"]
		if amount <= 0 or elig_ids.is_empty():
			continue

		# Determine winner(s) in this pot's eligible set.
		var best_rank = null
		var winners:  Array = []

		for pid in elig_ids:
			if not hand_results.has(pid):
				continue
			var r = hand_results[pid]
			if best_rank == null:
				best_rank = r
				winners   = [pid]
			else:
				var cmp := HandEvaluator.compare_rank(r, best_rank)
				if cmp > 0:
					best_rank = r
					winners   = [pid]
				elif cmp == 0:
					winners.append(pid)

		if winners.is_empty():
			continue

		var payouts := SidePot.distribute_pot_evenly(amount, winners, order, dealer_idx)
		for pid in payouts.keys():
			total_payouts[pid] = total_payouts.get(pid, 0) + int(payouts[pid])

	# Apply payouts.
	for pid in total_payouts.keys():
		var award: int = int(total_payouts[pid])
		if players.has(pid):
			(players[int(pid)] as Player).chips += award
			_log("  Peer %d awarded %d chips" % [pid, award])

	pot = 0

	# ── Build the public showdown reveal ──
	var reveal_data: Array = []
	for pid in contenders:
		if not hand_results.has(pid):
			continue
		var hole:   Array = host_hole_cards.get(pid, [])
		var result        = hand_results[pid]

		var best5_dicts: Array = []
		for c in result["best5"]:
			best5_dicts.append((c as Card).to_dict())

		var hole_dicts: Array = []
		for c in hole:
			hole_dicts.append((c as Card).to_dict())

		reveal_data.append({
			"id":           pid,
			"player_name":  (players[pid] as Player).player_name,
			"hole_cards":   hole_dicts,
			"category":     int(result["category"]),
			"category_str": HandEvaluator.category_to_string(int(result["category"])),
			"tiebreak":     result["tiebreak"],
			"best5":        best5_dicts,
			"won":          total_payouts.has(pid) and int(total_payouts.get(pid, 0)) > 0,
			"payout":       total_payouts.get(pid, 0),
		})

	var winners_list: Array = []
	for pid in total_payouts.keys():
		winners_list.append(pid)

	var showdown_result := {
		"players": reveal_data,
		"winners": winners_list,
	}

	last_showdown_result = showdown_result
	rpc_sync_showdown_result.rpc(showdown_result)
	emit_signal("showdown_result_received", showdown_result)

	# Return to WAITING — host must manually start the next hand.
	_set_state(GameState.WAITING)
	rpc_set_state.rpc(int(GameState.WAITING))
	_broadcast_players()
	host_broadcast_public_table()


## Host → all clients: deliver the showdown result for display.
@rpc("authority", "reliable")
func rpc_sync_showdown_result(result: Dictionary) -> void:
	last_showdown_result = result
	emit_signal("showdown_result_received", result)

# ══════════════════════════════════════════════════════════════════════════════
# Host admin — force restart
# ══════════════════════════════════════════════════════════════════════════════

## Abort the current hand (if any) and return immediately to WAITING.
## Chips are NOT redistributed; use for error recovery only.
func host_force_restart() -> void:
	if not multiplayer.is_server():
		return
	_log("Force restart requested")
	_stop_action_timer()
	community_cards.clear()
	pot = 0
	contributions.clear()
	_needs_to_act.clear()
	for pid in players.keys():
		var p: Player = players[pid]
		p.current_bet = 0
		p.is_folded   = false
	rpc_clear_hole_cards.rpc()
	my_hole_cards.clear()
	_set_state(GameState.WAITING)
	rpc_set_state.rpc(int(GameState.WAITING))
	_broadcast_players()
	host_broadcast_public_table()

# ══════════════════════════════════════════════════════════════════════════════
# Utilities
# ══════════════════════════════════════════════════════════════════════════════

func _log(msg: String) -> void:
	print("[GameManager] " + msg)
	emit_signal("log_message", msg)
