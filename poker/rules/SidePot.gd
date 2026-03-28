## res://poker/rules/SidePot.gd
##
## Builds side pots from per-player total contributions for a hand,
## then distributes each pot among eligible winners.
##
## Side-pot algorithm:
##   Sort the unique contribution "levels" ascending.
##   For each level, the pot layer = (level - prev_level) × number_of_payers_at_or_above_level.
##   Eligible winners for that layer = those who contributed >= level AND are not folded.
##
## Remainder distribution rule (per spec):
##   share    = pot_amount / winner_count  (integer division)
##   remainder = pot_amount % winner_count
##   Distribute remainder chips one-by-one to winners starting from the player
##   immediately left of the dealer, going clockwise, until remainder runs out.

class_name SidePot
extends RefCounted


## Build side pots.
##
## contributions     : Dictionary  peer_id (int) -> total_chips_put_in_this_hand (int)
## eligible_peer_ids : Array[int]  peer IDs that have not folded (can win)
##
## Returns Array of Dictionaries:
##   { "amount": int, "eligible": Array }
static func build_side_pots(contributions: Dictionary,
		eligible_peer_ids: Array) -> Array:

	# Collect all non-zero contribution levels.
	var levels: Array = []
	for pid in contributions.keys():
		var v: int = int(contributions[pid])
		if v > 0:
			levels.append(v)
	levels.sort()

	# Deduplicate.
	var unique_levels: Array = _unique_sorted(levels)

	var pots: Array = []
	var prev := 0

	for level in unique_levels:
		var layer: int = level - prev
		if layer <= 0:
			prev = level
			continue

		# Every player who contributed >= this level pays `layer` into this pot.
		var payers: Array = []
		for pid in contributions.keys():
			if int(contributions[pid]) >= level:
				payers.append(int(pid))

		var amount: int = layer * payers.size()
		if amount <= 0:
			prev = level
			continue

		# Eligible winners for this layer: must have paid AND must not have folded.
		var elig: Array = []
		for eid in eligible_peer_ids:
			if payers.has(eid):
				elig.append(eid)

		pots.append({ "amount": amount, "eligible": elig })
		prev = level

	return pots


## Distribute `amount` chips evenly among `winners`.
##
## dealer_order   : Array of ALL peer IDs in clockwise seat order
## dealer_index   : index of the dealer in dealer_order
##
## Returns Dictionary  peer_id -> chips_awarded
static func distribute_pot_evenly(amount: int, winners: Array,
		dealer_order: Array, dealer_index: int) -> Dictionary:

	var payouts: Dictionary = {}
	if winners.is_empty() or amount <= 0:
		return payouts

	var n: int = winners.size()
	var share: int = amount / n
	var remainder: int = amount % n

	# Give every winner their equal share first.
	for w in winners:
		payouts[w] = payouts.get(w, 0) + share

	# Distribute remainder chips one-by-one starting from the player
	# immediately left of the dealer (dealer_index + 1), going clockwise,
	# giving only to winners.
	if remainder > 0 and not dealer_order.is_empty():
		var start: int = (dealer_index + 1) % dealer_order.size()
		var checked := 0
		while remainder > 0 and checked < dealer_order.size() * 2:
			var pid = dealer_order[(start + checked) % dealer_order.size()]
			if winners.has(pid):
				payouts[pid] = payouts.get(pid, 0) + 1
				remainder -= 1
			checked += 1

	return payouts


## Return a sorted array with duplicates removed.
static func _unique_sorted(sorted_arr: Array) -> Array:
	var out: Array = []
	var last = null
	for v in sorted_arr:
		if last == null or v != last:
			out.append(v)
		last = v
	return out
