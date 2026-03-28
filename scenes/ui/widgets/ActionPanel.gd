## res://scenes/ui/widgets/ActionPanel.gd
##
## Minimal betting action panel: Fold / Check-or-Call / Raise-To.
##
## The parent scene (Table.gd) is responsible for:
##   • Showing / hiding this panel depending on whose turn it is.
##   • Calling set_call_text() to toggle "Check" / "Call (N)".
##   • Calling set_timer() every second with the countdown.
##   • Calling set_min_raise() so the raise input starts at a sensible value.

extends Control
class_name ActionPanel

# ──────────────────────────────────────────────────────────────────────────────
# Signals emitted to Table.gd
# ──────────────────────────────────────────────────────────────────────────────

signal fold_pressed()
signal call_pressed()
## raise_to is the *total* bet amount this player wants to reach.
signal raise_pressed(raise_to: int)

# ──────────────────────────────────────────────────────────────────────────────
# Node references  (must match the scene tree defined in ActionPanel.tscn)
# ──────────────────────────────────────────────────────────────────────────────

@onready var _timer_label:    Label    = $VBox/TimerLabel
@onready var _fold_btn:       Button   = $VBox/Buttons/FoldBtn
@onready var _call_btn:       Button   = $VBox/Buttons/CallBtn
@onready var _raise_edit:     LineEdit = $VBox/Buttons/RaiseToEdit
@onready var _raise_btn:      Button   = $VBox/Buttons/RaiseBtn


func _ready() -> void:
	_fold_btn.text = "Fold"
	_call_btn.text = "Check / Call"
	_raise_btn.text = "Raise"

	_fold_btn.pressed.connect(func() -> void: emit_signal("fold_pressed"))
	_call_btn.pressed.connect(func() -> void: emit_signal("call_pressed"))
	_raise_btn.pressed.connect(_on_raise_btn_pressed)


func _on_raise_btn_pressed() -> void:
	var v := int(_raise_edit.text)
	emit_signal("raise_pressed", v)


## Update the call button label: "Check" or "Call (N)".
func set_call_text(text: String) -> void:
	_call_btn.text = text


## Update the countdown display.
func set_timer(seconds_left: int) -> void:
	_timer_label.text = "Your turn — %ds left" % seconds_left


## Pre-fill the raise input with the minimum legal raise amount.
func set_min_raise(amount: int) -> void:
	_raise_edit.text   = str(amount)
	_raise_edit.placeholder_text = "Raise to ..."
