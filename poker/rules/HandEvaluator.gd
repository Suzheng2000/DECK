## res://poker/rules/HandEvaluator.gd
##
## Evaluates the best 5-card poker hand from a 7-card set (2 hole + 5 community).
##
## Public API:
##   evaluate_best_of_7(cards7: Array) -> Dictionary
##       Returns { "category": int, "tiebreak": Array, "best5": Array[Card] }
##   compare_rank(a: Dictionary, b: Dictionary) -> int
##       Returns  1 if a beats b, -1 if b beats a, 0 if equal.
##   category_to_string(cat: int) -> String

class_name HandEvaluator
extends RefCounted

## Hand strength categories — higher integer = stronger hand.
enum Category {
	HIGH_CARD       = 0,
	ONE_PAIR        = 1,
	TWO_PAIR        = 2,
	THREE_OF_A_KIND = 3,
	STRAIGHT        = 4,
	FLUSH           = 5,
	FULL_HOUSE      = 6,
	FOUR_OF_A_KIND  = 7,
	STRAIGHT_FLUSH  = 8,
}


## Evaluate the best possible 5-card hand from exactly 7 cards.
## `cards7` is an Array of Card objects.
static func evaluate_best_of_7(cards7: Array) -> Dictionary:
	var best: Dictionary = {}
	# Iterate all C(7,5) = 21 five-card combinations by excluding 2 cards.
	for skip1 in range(7):
		for skip2 in range(skip1 + 1, 7):
			var five: Array = []
			for k in range(7):
				if k != skip1 and k != skip2:
					five.append(cards7[k])
			var result := _evaluate_5(five)
			if best.is_empty() or compare_rank(result, best) > 0:
				best = result
	return best


## Evaluate exactly 5 cards.
## Returns { "category": int, "tiebreak": Array[int], "best5": Array[Card] }
static func _evaluate_5(cards: Array) -> Dictionary:
	var ranks: Array = []
	var suits: Array = []
	for c in cards:
		ranks.append((c as Card).rank)
		suits.append((c as Card).suit)

	# Sort ranks descending for tiebreak comparisons.
	ranks.sort()
	ranks.reverse()

	var is_fl  := _is_flush(suits)
	var str_hi := _straight_high(ranks)

	# --- Straight Flush (includes Royal Flush) ---
	if is_fl and str_hi > 0:
		return { "category": Category.STRAIGHT_FLUSH,
				 "tiebreak": [str_hi],
				 "best5": cards }

	# Group cards by rank: [[count, rank], ...]  sorted count-desc then rank-desc.
	var groups := _group_by_rank(ranks)
	var counts: Array = []
	for g in groups:
		counts.append(g[0])

	# --- Four of a Kind ---
	if counts[0] == 4:
		return { "category": Category.FOUR_OF_A_KIND,
				 "tiebreak": [groups[0][1], groups[1][1]],
				 "best5": cards }

	# --- Full House ---
	if counts.size() >= 2 and counts[0] == 3 and counts[1] == 2:
		return { "category": Category.FULL_HOUSE,
				 "tiebreak": [groups[0][1], groups[1][1]],
				 "best5": cards }

	# --- Flush ---
	if is_fl:
		return { "category": Category.FLUSH,
				 "tiebreak": ranks,
				 "best5": cards }

	# --- Straight ---
	if str_hi > 0:
		return { "category": Category.STRAIGHT,
				 "tiebreak": [str_hi],
				 "best5": cards }

	# --- Three of a Kind ---
	if counts[0] == 3:
		var tb: Array = [groups[0][1]]
		for i in range(1, groups.size()):
			tb.append(groups[i][1])
		return { "category": Category.THREE_OF_A_KIND,
				 "tiebreak": tb,
				 "best5": cards }

	# --- Two Pair ---
	if counts.size() >= 2 and counts[0] == 2 and counts[1] == 2:
		var tb: Array = [groups[0][1], groups[1][1]]
		for i in range(2, groups.size()):
			tb.append(groups[i][1])
		return { "category": Category.TWO_PAIR,
				 "tiebreak": tb,
				 "best5": cards }

	# --- One Pair ---
	if counts[0] == 2:
		var tb: Array = [groups[0][1]]
		for i in range(1, groups.size()):
			tb.append(groups[i][1])
		return { "category": Category.ONE_PAIR,
				 "tiebreak": tb,
				 "best5": cards }

	# --- High Card ---
	return { "category": Category.HIGH_CARD,
			 "tiebreak": ranks,
			 "best5": cards }


## Returns true if all five cards share the same suit.
static func _is_flush(suits: Array) -> bool:
	var first: int = suits[0]
	for s in suits:
		if s != first:
			return false
	return true


## Returns the high-card rank of the straight, or 0 if not a straight.
## Handles A-2-3-4-5 (wheel) where the high card is 5.
static func _straight_high(sorted_desc: Array) -> int:
	# Wheel: A-2-3-4-5  → ranks are [14,5,4,3,2]
	if sorted_desc[0] == 14 and sorted_desc[1] == 5 and sorted_desc[2] == 4 \
			and sorted_desc[3] == 3 and sorted_desc[4] == 2:
		return 5

	# Normal straight: each rank must be exactly 1 less than the previous.
	for i in range(1, 5):
		if sorted_desc[i] != sorted_desc[i - 1] - 1:
			return 0
	return sorted_desc[0]


## Group ranks by frequency.
## Returns Array of [count, rank] sorted by count descending, then rank descending.
static func _group_by_rank(ranks: Array) -> Array:
	var count_map: Dictionary = {}
	for r in ranks:
		count_map[r] = count_map.get(r, 0) + 1

	var groups: Array = []
	for r in count_map.keys():
		groups.append([count_map[r], r])

	groups.sort_custom(func(a, b):
		if a[0] != b[0]:
			return a[0] > b[0]
		return a[1] > b[1]
	)
	return groups


## Compare two hand-rank Dictionaries (output of evaluate_best_of_7 / _evaluate_5).
## Returns  1 if a beats b
##          -1 if b beats a
##           0 if exactly equal (true split)
static func compare_rank(a: Dictionary, b: Dictionary) -> int:
	var cat_a: int = int(a["category"])
	var cat_b: int = int(b["category"])
	if cat_a != cat_b:
		return 1 if cat_a > cat_b else -1

	var tb_a: Array = a["tiebreak"]
	var tb_b: Array = b["tiebreak"]
	for i in range(mini(tb_a.size(), tb_b.size())):
		var va: int = int(tb_a[i])
		var vb: int = int(tb_b[i])
		if va != vb:
			return 1 if va > vb else -1
	return 0


## Human-readable name for a hand category.
static func category_to_string(cat: int) -> String:
	match cat:
		Category.STRAIGHT_FLUSH:  return "Straight Flush"
		Category.FOUR_OF_A_KIND:  return "Four of a Kind"
		Category.FULL_HOUSE:      return "Full House"
		Category.FLUSH:           return "Flush"
		Category.STRAIGHT:        return "Straight"
		Category.THREE_OF_A_KIND: return "Three of a Kind"
		Category.TWO_PAIR:        return "Two Pair"
		Category.ONE_PAIR:        return "One Pair"
		Category.HIGH_CARD:       return "High Card"
	return "Unknown"
