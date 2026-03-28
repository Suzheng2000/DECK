## res://poker/cards/Deck.gd
##
## A standard 52-card deck. Supports shuffle and draw operations.
## Host creates one Deck per hand; clients never access this directly.

class_name Deck
extends RefCounted

## The ordered list of cards remaining in the deck.
var cards: Array = []


func _init() -> void:
	_build()


## Populate the deck with all 52 cards (4 suits × 13 ranks).
func _build() -> void:
	cards.clear()
	for s in range(4):          # suits 0-3
		for r in range(2, 15):  # ranks 2-14
			cards.append(Card.new(r, s))


## Fisher-Yates shuffle using Godot's built-in Array.shuffle().
func shuffle() -> void:
	cards.shuffle()


## Draw and return the top card. Returns null if the deck is empty.
func draw_one() -> Card:
	if cards.is_empty():
		push_error("Deck.draw_one: deck is empty!")
		return null
	return cards.pop_back() as Card


## Draw `count` cards from the top. May return fewer if the deck runs out.
func draw_many(count: int) -> Array:
	var drawn: Array = []
	for _i in range(count):
		var c := draw_one()
		if c != null:
			drawn.append(c)
	return drawn


## Number of cards remaining.
func remaining() -> int:
	return cards.size()
