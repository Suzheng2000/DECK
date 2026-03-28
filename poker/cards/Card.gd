## res://poker/cards/Card.gd
##
## Represents a single playing card with a rank (2-14) and a suit (0-3).
## Rank 14 = Ace (high); also treated as rank 1 in the low-straight check.

class_name Card
extends RefCounted

## Suit constants (stored as ints for easy serialisation).
enum Suit { CLUBS = 0, DIAMONDS = 1, HEARTS = 2, SPADES = 3 }

## Rank: 2 (Two) through 14 (Ace).
var rank: int

## Suit: one of the Suit enum values.
var suit: int


func _init(r: int, s: int) -> void:
	rank = r
	suit = s


## Human-readable display string, e.g. "A♠" or "10♦".
func display() -> String:
	const RANK_NAMES := ["", "", "2", "3", "4", "5", "6", "7", "8",
						 "9", "10", "J", "Q", "K", "A"]
	const SUIT_SYMBOLS := ["♣", "♦", "♥", "♠"]
	return RANK_NAMES[rank] + SUIT_SYMBOLS[suit]


## Serialize to a plain Dictionary for RPC / storage.
func to_dict() -> Dictionary:
	return {"rank": rank, "suit": suit}


## Deserialize from a Dictionary produced by to_dict().
static func from_dict(d: Dictionary) -> Card:
	return Card.new(int(d["rank"]), int(d["suit"]))
