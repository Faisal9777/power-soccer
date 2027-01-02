extends Node3D

## Local visual proxy for the predicting player.
## Provides C0-continuous physics interpolation plus smooth exponential error decay
## after server reconciliation so corrections glide smoothly instead of snapping.

var _err: Vector3 = Vector3.ZERO
var _t_prev: Transform3D
var _t_curr: Transform3D
var _have := false
var _anchor: Node3D = null

@export var error_decay_rate: float = 12.0   # Exponential decay rate (1/s); ~95% converged in 250ms
@export var deadzone: float = 0.015          # Ignore sub-1.5cm reconciliation noise
@export var max_visual_error: float = 3.0    # Cap visual lag offset so spikes never pull behind walls
@export var snap_dist: float = 6.0           # Instant teleport threshold (respawn / goal reset)

func _ready() -> void:
	# Run before Camera3D._process() so the camera never lags one extra render frame
	process_priority = -10

func init(anchor: Node, controller: PlayerController) -> void:
	_setup_anchor(anchor)
	if not controller.on_reconciled.is_connected(_calculate_error):
		controller.on_reconciled.connect(_calculate_error)
	if not controller.on_predicted.is_connected(_update_visual_position):
		controller.on_predicted.connect(_update_visual_position)

func snap_to(gb_transform: Transform3D) -> void:
	global_transform = gb_transform
	_t_prev = gb_transform
	_t_curr = gb_transform
	_err = Vector3.ZERO
	_have = true

func _process(delta: float) -> void:
	_smooth_local_view(delta)

func _smooth_local_view(delta: float) -> void:
	if not _have:
		return

	var frac := Engine.get_physics_interpolation_fraction()
	var base := _t_prev.interpolate_with(_t_curr, frac)

	if _err.length_squared() > 1e-6:
		_err *= exp(-error_decay_rate * maxf(delta, 0.0))
		if _err.length() < 0.002:
			_err = Vector3.ZERO

	# Keep basis from the anchor's live orientation when available
	var out_basis := base.basis
	if is_instance_valid(_anchor):
		out_basis = _anchor.global_transform.basis
	global_transform = Transform3D(out_basis, base.origin + _err)

func _calculate_error(error_delta: Vector3, new_transform: Transform3D, is_teleport: bool = false) -> void:
	if not _have:
		snap_to(new_transform)
		return

	var d := error_delta.length()
	if is_teleport or d > snap_dist:
		snap_to(new_transform)
		return

	# Shift the interpolation endpoints along with the reconciled physics body so
	# adding error_delta to _err yields exact C0 visual continuity (zero pop).
	_t_prev.origin -= error_delta
	_t_curr.origin -= error_delta

	if d >= deadzone:
		_err += error_delta
		var err_len := _err.length()
		if err_len > max_visual_error:
			_err = (_err / err_len) * max_visual_error

func _setup_anchor(anchor: Node) -> void:
	_anchor = anchor as Node3D
	if is_instance_valid(_anchor):
		_t_prev = _anchor.global_transform
		_t_curr = _anchor.global_transform
		global_transform = _t_curr
		_err = Vector3.ZERO
		_have = true

func _update_visual_position(new_xf: Transform3D) -> void:
	if not _have:
		snap_to(new_xf)
		return
	_t_prev = _t_curr
	_t_curr = new_xf
