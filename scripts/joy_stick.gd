extends Control

@export var radius: float = 110.0
@export var deadzone: float = 0.12
@export var overdrive_distance: float = 20.0
@export var knob_only_activation: bool = false

@export_group("Ring Visuals")
@export var show_rings: bool = true
@export var walk_ring_alpha: float = 0.16
@export var sprint_ring_alpha: float = 0.20
@export var sprint_ring_active_alpha: float = 0.38
@export var ring_width: float = 2.0
@export var sprint_ring_width: float = 2.0
@export var sprint_pulse_speed: float = 3.0

# Public API
var vector: Vector2 = Vector2.ZERO
var dir: Vector2 = Vector2.ZERO
var mag: float = 0.0
var is_active: bool = false
var is_sprinting: bool = false

var _touch_id: int = -1
var _prev_mag: float = 0.0
var _is_sprinting_previous: bool = false
var _ring_time: float = 0.0

@onready var _knob: Control = ($Knob as Control) if has_node("Knob") else null
@onready var _base: Control = ($Base as Control) if has_node("Base") else null

signal vector_changed(vec: Vector2, mag: float)
signal pressed()
signal released()

func _ready() -> void:
	if _knob:
		_knob.pivot_offset = _knob.size * 0.5
		_knob.position = size * 0.5 - _knob.size * 0.5
	if _base:
		_base.position = Vector2.ZERO
		_base.size = size

func _process(delta: float) -> void:
	if not show_rings:
		return

	if is_sprinting:
		_ring_time += delta * sprint_pulse_speed
	else:
		_ring_time = 0.0

	queue_redraw()

func _draw() -> void:
	if not show_rings:
		return

	var center := size * 0.5

	draw_arc(
		center,
		radius,
		0.0,
		TAU,
		64,
		Color(1.0, 1.0, 1.0, walk_ring_alpha),
		ring_width,
		true
	)

	var sprint_radius := radius + overdrive_distance
	var sprint_alpha := sprint_ring_alpha

	if is_sprinting:
		var pulse := (sin(_ring_time) + 1.0) * 0.5
		sprint_alpha = lerpf(
			sprint_ring_alpha,
			sprint_ring_active_alpha,
			pulse
		)

	draw_arc(
		center,
		sprint_radius,
		0.0,
		TAU,
		64,
		Color(1.0, 1.0, 1.0, sprint_alpha),
		sprint_ring_width,
		true
	)

func _gui_input(event: InputEvent) -> void:
	# Mouse (optional for desktop)
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed:
			if _touch_id == -1 and _can_claim(mb.position):
				_claim_pointer(-1, mb.position)
		else:
			if _touch_id == -1:
				_release_pointer()
		return

	if event is InputEventMouseMotion:
		if _touch_id == -1 and is_active:
			_update_vector((event as InputEventMouseMotion).position)
		return

	# Touch (mobile)
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			if _touch_id == -1 and _can_claim(st.position):
				_claim_pointer(st.index, st.position)
		else:
			if st.index == _touch_id:
				_release_pointer()
		return

	if event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if sd.index == _touch_id:
			_update_vector(sd.position)
		return

func _can_claim(local_pos: Vector2) -> bool:
	if not knob_only_activation or _knob == null:
		return true
	return (_knob.get_rect() as Rect2).grow(16.0).has_point(local_pos)

func _claim_pointer(id: int, local_pos: Vector2) -> void:
	_touch_id = id
	is_active = true
	pressed.emit()
	_update_vector(local_pos)

func _release_pointer() -> void:
	_touch_id = -1
	is_active = false
	vector = Vector2.ZERO
	dir = Vector2.ZERO
	mag = 0.0
	is_sprinting = false
	_prev_mag = 0.0
	_is_sprinting_previous = false
	_move_knob(Vector2.ZERO)
	vector_changed.emit(vector, mag)
	released.emit()

func _update_vector(local_pos: Vector2) -> void:
	var center: Vector2 = size * 0.5
	var delta_local: Vector2 = local_pos - center
	var v_raw := Vector2(delta_local.x, -delta_local.y)
	var raw_length := v_raw.length()
	var sprint_radius := radius + overdrive_distance
	is_sprinting = raw_length >= sprint_radius

	var v := v_raw
	if raw_length > radius:
		v = v_raw.normalized() * radius

	var new_mag := v.length() / radius
	var out := v / radius

	if new_mag < deadzone:
		out = Vector2.ZERO
		new_mag = 0.0
		is_sprinting = false

	var magnitude_changed := not is_equal_approx(new_mag, _prev_mag)
	if out != vector or magnitude_changed or is_sprinting != _is_sprinting_previous:
		vector = out
		_prev_mag = new_mag
		mag = new_mag
		dir = (vector.normalized() if mag > 0.0 else Vector2.ZERO)
		vector_changed.emit(vector, mag)

	_is_sprinting_previous = is_sprinting
	_move_knob(v)

func _move_knob(v_game_up: Vector2) -> void:
	if _knob:
		_knob.position = (size * 0.5) + Vector2(v_game_up.x, -v_game_up.y) - _knob.size * 0.5
