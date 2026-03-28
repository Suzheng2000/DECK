## res://poker/model/Player.gd
##
## Public player data that is safe to broadcast to all peers.
## Hole cards are intentionally NOT stored here; they are managed
## privately by GameManager (host_hole_cards / my_hole_cards).

class_name Player
extends RefCounted

## The peer ID assigned by the multiplayer system. Used as the unique key.
var id: int = 0

## Display name chosen by the player at the lobby screen.
var player_name: String = ""

## Current chip count.
var chips: int = 1000

## Amount this player has bet in the *current betting street* (reset each street).
var current_bet: int = 0

## Whether this player has folded this hand.
var is_folded: bool = false


func _init(peer_id: int, pname: String, buy_in: int) -> void:
	id = peer_id
	player_name = pname
	chips = buy_in


## Serialize to a Dictionary suitable for RPC transmission (no hole cards).
func to_dict() -> Dictionary:
	return {
		"id": id,
		"player_name": player_name,
		"chips": chips,
		"current_bet": current_bet,
		"is_folded": is_folded,
	}


## Apply data received from a sync RPC.
func apply_dict(d: Dictionary) -> void:
	player_name = str(d.get("player_name", player_name))
	chips       = int(d.get("chips", chips))
	current_bet = int(d.get("current_bet", current_bet))
	is_folded   = bool(d.get("is_folded", is_folded))
