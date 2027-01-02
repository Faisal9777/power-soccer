extends Node
## Runs one lesson inside your real world scene, offline.
## world.gd (networking + match rules) is removed from the instance and this node does
## what the host does: same Player, camera, input buffer and LocalController.
##
## To add a new kind of step, write a _check_<name>() below and use it in
## tutorial_lessons.gd.

const Lessons := preload("res://scripts/tutorial/tutorial_lessons.gd")

const ME := 1
const TEAMMATE := 2
const OPPONENT := 3
const GOLD := Color("ffab45")
const TURQUOISE := Color("28f2d8")
const POINTER_TEXT := {"ball": "Ball", "ring": "Here", "enemy_goal": "Score here",
	"own_goal": "Your goal", "dummy": ""}

var lesson_index := 0
var lesson: Dictionary
var step: Dictionary = {}
var step_index := -1

var world: Node
var player: Player
var dummy: Player
var ball: RigidBody3D
var cam
var controller: LocalController

var _player_scene: PackedScene
var _ball_scene: PackedScene
var _mobile := OS.has_feature("mobile")
var _quit_on_back := true

# field geometry, read from the scene
var _center: Vector3
var _enemy_goal: Node3D
var _own_goal: Node3D
var _fwd: Vector3
var _right: Vector3
var _player_y := 1.0
var _ball_layer := 0
var _ball_mask := 0

# per-step tracking
var _progress := 0.0
var _complete_in := -1.0
var _lost_time := 0.0
var _roll_time := 0.0
var _scored := false
var _kicked := false
var _seen_kick := 0.0
var _peak_charge := 0.0
var _peak_aim := 0.0
var _side_input := false
var _prev_yaw := 0.0
var _prev_pos := Vector3.ZERO
var _prev_cooldown := 0.0
var _prev_ball_speed := 0.0

# visuals
var _title_label: Label
var _text_label: Label
var _hint_label: Label
var _bar: ProgressBar
var _hint_time := 0.0
var _pointer: Label3D
var _ring: MeshInstance3D
var _menu: CanvasLayer
var _pulsing: Array = []


# ---------------------------------------------------------------- entering

func start(tree: SceneTree, index: int) -> void:
	lesson_index = index
	lesson = Lessons.LESSONS[index]

	var w: Node = (load(Scenes.WORLD) as PackedScene).instantiate()
	_ball_scene = w.get("ball_packed")
	_player_scene = w.get("player_scene")
	if _player_scene == null:
		_player_scene = load(Scenes.PLAYER)
	for property in ["pause_btn", "score_btn"]:
		var button = w.get(property)
		if button is CanvasItem:
			button.visible = false
	w.set_script(null)  # no networking, no match rules
	w.name = "World"    # several scripts look up /root/World/...
	w.add_child(self)
	_enter.call_deferred(tree, w)


func _enter(tree: SceneTree, new_world: Node) -> void:
	var old := tree.current_scene
	if old:
		old.get_parent().remove_child(old)
		if Engine.has_meta("tutorial_title"):
			old.queue_free()  # that was the previous lesson (restart / next)
		else:
			Engine.set_meta("tutorial_title", old)  # keep the title screen alive
	tree.paused = false
	# Offline peer: is_server() is true and our id is 1, so Player simulates itself.
	tree.get_multiplayer().multiplayer_peer = OfflineMultiplayerPeer.new()
	GameState.reset_lobby()
	tree.root.add_child(new_world)
	tree.current_scene = new_world


func _ready() -> void:
	world = get_parent()
	process_mode = Node.PROCESS_MODE_ALWAYS  # Esc must work while paused
	_quit_on_back = get_tree().quit_on_go_back
	get_tree().quit_on_go_back = false
	GameState.is_paused = false

	_read_field()
	_spawn_ball()
	player = _spawn_player(ME, _my_name(), GameState.Team.BLUE, _start_pos())
	_attach_local_control()
	_prepare_ui()
	_build_hud()
	_build_markers()
	_connect_zone("Teams/TeamRed/Goal_B/ScoreZone", _on_enemy_goal)
	_connect_zone("Teams/TeamBlue/Goal_A/ScoreZone", _on_own_goal)


func _exit_tree() -> void:
	get_tree().paused = false
	get_tree().quit_on_go_back = _quit_on_back
	GameState.is_paused = false
	GameState.reset_lobby()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)


# ---------------------------------------------------------------- setup

func _my_name() -> String:
	return Settings.player_name if Settings.player_name != "" else "You"


func _read_field() -> void:
	_center = (world.get_node("BallSpawn") as Node3D).global_position
	_enemy_goal = world.get_node("Teams/TeamRed/Goal_B")
	_own_goal = world.get_node("Teams/TeamBlue/Goal_A")
	_fwd = _flat(_enemy_goal.global_position - _center).normalized()
	_right = _fwd.cross(Vector3.UP)
	var spawn := world.get_node_or_null("Teams/TeamBlue/Spawns/Spawn1") as Node3D
	_player_y = spawn.global_position.y if spawn else _center.y + 1.0


func _spawn_ball() -> void:
	ball = _ball_scene.instantiate() as RigidBody3D
	ball.name = "Ball"
	ball.add_to_group("ball")
	world.get_node("BallHolder").add_child(ball)
	ball.global_position = _at_ball_height(_center)
	_ball_layer = ball.collision_layer
	_ball_mask = ball.collision_mask


func _spawn_player(id: int, display_name: String, team: int, pos: Vector3) -> Player:
	GameState.roster[id] = {"name": display_name, "team": team, "ready": true,
		"role": GameState.Role.FORWARD, "is_bot": id != ME}
	var p := _player_scene.instantiate() as Player
	p.name = "Tutorial%d" % id
	p.owner_peer_id = id
	world.get_node("Players").add_child(p, true)
	p.global_position = pos
	p.freeze(false)
	GameState.roster[id]["player_path"] = p.get_path()
	return p


func _attach_local_control() -> void:
	cam = world.get_node("Scene/Camera3D")
	var stick := world.get_node_or_null("CanvasLayer/UI/JoyStick") as Control
	var source := InputSource.new()
	source.process_mode = Node.PROCESS_MODE_PAUSABLE
	add_child(source)
	source.move_stick = stick
	cam.init(player, stick)
	cam.shoot_drag_cancelled.connect(source.suppress_next_shoot_release)
	controller = LocalController.new(player, ME, _my_name(), GameState.Team.BLUE,
			cam, ball, stick, LocalInputBuffer.new(source))
	controller.can_process = true
	controller.freeze(false)
	# Shorter than a real match so people can retry.
	player.tackle_cooldown_dur = 2.0
	player.assist_pass_cooldown_dur = 2.0


func _prepare_ui() -> void:
	var ui := world.get_node_or_null("CanvasLayer/UI")
	if ui == null:
		return
	if not _mobile:
		for child in ui.get_children():
			if child is CanvasItem and not String(child.name) in ["GoalMarkers", "BallMarker"]:
				child.hide()
		return
	for node in ui.find_children("Ability*", "", true, false):
		node.hide()  # grapple isn't taught yet
	var plastic: Material = load("res://materials/touch_button_plastic.tres")
	for node in ui.find_children("*", "TouchScreenButton", true, false):
		node.material = plastic
	_apply_saved_layout.call_deferred()


## Same rules as world.gd, so a custom button layout applies here too.
func _apply_saved_layout() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	var layer := world.get_node_or_null("CanvasLayer")
	if layer == null:
		return
	for key in Settings.layout_state:
		var item := layer.get_node_or_null(NodePath(key)) as CanvasItem
		var s: Dictionary = Settings.layout_state[key]
		if item is Control and s.get("t") == "c":
			var c := item as Control
			c.anchor_left = s["al"]
			c.anchor_top = s["at"]
			c.anchor_right = s["ar"]
			c.anchor_bottom = s["ab"]
			c.offset_left = s["ol"]
			c.offset_top = s["ot"]
			c.offset_right = s["or"]
			c.offset_bottom = s["ob"]
		elif item and s.has("p"):
			item.position = s["p"]


func _connect_zone(path: String, callback: Callable) -> void:
	var zone := world.get_node_or_null(path) as Area3D
	if zone:
		zone.body_entered.connect(callback)
	else:
		push_warning("Tutorial: missing " + path)


# ---------------------------------------------------------------- steps

func _next_step() -> void:
	step_index += 1
	_complete_in = -1.0
	if step_index >= (lesson["steps"] as Array).size():
		_finish()
		return
	step = lesson["steps"][step_index]
	if _mobile and step.has("action") and _touch_buttons(step["action"]).is_empty():
		push_warning("Tutorial: no touch button for '%s', step skipped." % step["action"])
		_next_step()
		return
	_setup_step()
	_refresh_hud()


func _setup_step() -> void:
	if player.tackle_active:  # don't carry a slide into the next step
		player._end_tackle_server()
	if not step.get("keep_latch", false):
		_release_latches()
	_remove_dummy()

	match step.get("player", ""):
		"start":
			_place_player(_start_pos(), _enemy_goal.global_position)
		"penalty":
			_place_player(_at_player_height(_penalty_pos() - _fwd * 3.0), _enemy_goal.global_position)

	match step.get("spawn", ""):
		"teammate":
			dummy = _spawn_dummy(TEAMMATE, "Teammate", GameState.Team.BLUE, _fwd * 10.0 + _right * 4.0)
		"opponent":
			dummy = _spawn_dummy(OPPONENT, "Opponent", GameState.Team.RED, _fwd * 8.0)
			_give_ball_to_dummy()

	if step.has("ball"):
		_place_step_ball()
	if step.get("point_at", "") == "ring":
		_ring.global_position = _on_floor(player.global_position + _fwd * 7.0 + _right * 4.0)

	_progress = 0.0
	_lost_time = 0.0
	_roll_time = 0.0
	_scored = false
	_prev_yaw = controller.look_yaw
	_prev_pos = player.global_position
	_seen_kick = ball.get_meta("last_kick_time_sec", 0.0)
	player._cooldowns["tackle"] = 0.0
	player._cooldowns["assist_pass"] = 0.0


func _place_player(pos: Vector3, look_target: Vector3) -> void:
	player.velocity = Vector3.ZERO
	controller.set_position(Transform3D(Basis.IDENTITY, pos))
	var dir := _flat(look_target - pos)
	controller.look_yaw = atan2(-dir.x, -dir.z)
	controller.look_pitch = -0.25
	player.set_look_rotation(controller.look_yaw, controller.look_pitch)
	if _mobile:  # with touch look, the camera owns the angles
		cam._yaw = controller.look_yaw
		cam._pitch = controller.look_pitch


func _spawn_dummy(id: int, display_name: String, team: int, offset: Vector3) -> Player:
	var pos := _at_player_height(player.global_position + offset)
	var p := _spawn_player(id, display_name, team, pos)
	var to_me := _flat(player.global_position - pos)
	p.set_look_rotation(atan2(-to_me.x, -to_me.z), 0.0)
	p.latch_stamina_drain = 0.0
	if p.body_mesh is MeshInstance3D:
		var paint := StandardMaterial3D.new()
		paint.albedo_color = Color(0.2, 0.6, 1.0) if team == GameState.Team.BLUE else Color(1.0, 0.3, 0.3)
		p.body_mesh.material_override = paint
	return p


func _remove_dummy() -> void:
	if not is_instance_valid(dummy):
		return
	GameState.roster.erase(dummy.owner_peer_id)
	dummy.get_parent().remove_child(dummy)
	dummy.queue_free()
	dummy = null


func _give_ball_to_dummy() -> void:
	var toward_me := _flat(player.global_position - dummy.global_position).normalized()
	_place_ball(_at_ball_height(dummy.global_position + toward_me * 1.2))
	dummy.latch_mode_active = true
	dummy._latch_ball_server(ball)


# ---------------------------------------------------------------- ball

func _release_latches() -> void:
	for p in [player, dummy]:
		if is_instance_valid(p):
			p.latch_mode_active = false
			p._unlatch_ball_server()
	ball.freeze = false
	ball.collision_layer = _ball_layer
	ball.collision_mask = _ball_mask


func _place_ball(pos: Vector3, velocity := Vector3.ZERO) -> void:
	_release_latches()
	ball.global_position = pos
	ball.linear_velocity = velocity
	ball.angular_velocity = Vector3.ZERO
	ball.sleeping = false


func _place_step_ball() -> void:
	match step.get("ball", ""):
		"center":
			_place_ball(_at_ball_height(_center))
		"penalty":
			_place_ball(_penalty_pos())
		"front":
			_place_ball(_in_front(2.5))
		"roll":
			var from := _in_front(9.0)
			_place_ball(from, _flat(player.global_position - from).normalized() * 6.0)


func _reset_ball() -> void:
	_lost_time = 0.0
	if step.get("ball", "") in ["center", "penalty"]:
		_place_step_ball()
	else:
		_place_ball(_in_front(2.5))


func _on_enemy_goal(body: Node3D) -> void:
	if body != ball:
		return
	_scored = true
	_show_hint("Goal!", GOLD)
	if step.get("check", "") != "goal":
		_reset_ball.call_deferred()


func _on_own_goal(body: Node3D) -> void:
	if body != ball:
		return
	_show_hint("That was your own goal.", GOLD)
	_reset_ball.call_deferred()


# ---------------------------------------------------------------- loop

func _physics_process(delta: float) -> void:
	if controller == null or get_tree().paused:
		return
	if step_index < 0:
		_next_step()  # first tick, once physics bodies exist
		return

	# Players simulate before this node (tree order), so read the results first...
	_track_shot()
	if _complete_in >= 0.0:
		_complete_in -= delta
		if _complete_in < 0.0:
			_next_step()
	elif not step.is_empty() and call("_check_" + step["check"], delta):
		_complete_in = 1.0
		_show_hint("Nice!")

	_prev_yaw = controller.look_yaw
	_prev_pos = player.global_position
	_prev_cooldown = player._cooldowns["shoot"]
	_prev_ball_speed = ball.linear_velocity.length()

	_keep_practice_going(delta)
	_update_markers()
	if is_instance_valid(dummy):
		dummy.velocity.x = 0.0
		dummy.velocity.z = 0.0
		dummy.move_and_slide()
	if not get_tree().paused:
		controller.physics_tick(delta)  # ...then feed input, as the host does


func _process(delta: float) -> void:
	if controller == null or get_tree().paused:
		return
	controller.process_tick(delta)  # stamina and charge bars

	_hint_time -= delta
	if _hint_time <= 0.0:
		_hint_label.text = ""
	_hint_label.visible = _hint_label.text != ""
	_bar.visible = step.get("check", "") in ["look", "sprint", "air_move", "carry"]
	if _bar.visible:
		_bar.value = 100.0 * _progress / float(step["amount"])

	var glow := 0.6 + 0.4 * sin(Time.get_ticks_msec() / 150.0)
	for button in _pulsing:
		button.self_modulate = Color(1.0, 1.0, glow)


func _track_shot() -> void:
	var t: float = ball.get_meta("last_kick_time_sec", 0.0)
	_kicked = t != _seen_kick and ball.get_meta("last_kicker_id", 0) == ME
	_seen_kick = t
	if _kicked:
		return  # keep the values from just before the kick
	if player._charge <= 0.001:
		_peak_charge = 0.0
		_peak_aim = 0.0
		_side_input = false
	else:
		_peak_charge = maxf(_peak_charge, player._charge)
		_peak_aim = maxf(_peak_aim, absf(player._aim_az) + absf(player._aim_el))
		_side_input = absf(_move_input().x) > 0.5


func _keep_practice_going(delta: float) -> void:
	if not lesson.get("real_stamina", false):
		player._stamina = maxf(player._stamina, 60.0)
	# fell off the platform
	if player.global_position.y < _center.y - 10.0:
		_place_player(_start_pos(), _enemy_goal.global_position)
	if ball.global_position.y < _center.y - 10.0:
		_reset_ball()
	if _complete_in >= 0.0:
		return

	if step.get("ball", "") == "roll":
		_roll_time += delta
		if _roll_time > 4.0:
			_roll_time = 0.0
			_place_step_ball()
	elif step.get("spawn", "") == "opponent":
		var nobody_has_it := not player.ball_latched and not dummy.ball_latched
		_lost_time = _lost_time + delta if nobody_has_it else 0.0
		if _lost_time > 3.0:
			_setup_step()
	elif step.is_empty() or step.has("ball") or step.get("keep_latch", false):
		var lost := not player.ball_latched \
				and ball.global_position.distance_to(player.global_position) > 12.0
		_lost_time = _lost_time + delta if lost else 0.0
		if _lost_time > 3.0:
			_reset_ball()


# ---------------------------------------------------------------- step checks

func _check_look(_delta: float) -> bool:
	_progress += absf(wrapf(controller.look_yaw - _prev_yaw, -PI, PI))
	return _progress >= step["amount"]

func _check_reach(_delta: float) -> bool:
	return _flat(player.global_position - _ring.global_position).length() < 1.8

func _check_near_ball(_delta: float) -> bool:
	return _flat(player.global_position - ball.global_position).length() < 3.0

func _check_look_at(_delta: float) -> bool:
	var to := _flat(_target_of(step["point_at"]).global_position - cam.global_position)
	var facing := _flat(-cam.global_transform.basis.z)
	return facing.normalized().dot(to.normalized()) > 0.95

func _check_goal(_delta: float) -> bool:
	return _scored

func _check_sprint(delta: float) -> bool:
	if player._using_sprint:
		_progress += delta
	return _progress >= step["amount"]

func _check_stamina_low(_delta: float) -> bool:
	return player._stamina <= step["amount"]

func _check_stamina_high(_delta: float) -> bool:
	return player._stamina >= step["amount"]

func _check_jump(_delta: float) -> bool:
	return not player.is_on_floor() and player.velocity.y > 1.0

func _check_air_move(delta: float) -> bool:
	if not player.is_on_floor() and _move_input().length() > 0.5:
		_progress += delta
	return _progress >= step["amount"]

func _check_ball_in_range(_delta: float) -> bool:
	return player.aim_active

func _check_kick(_delta: float) -> bool:
	return _kicked

func _check_power_kick(_delta: float) -> bool:
	if _kicked and _peak_charge < step["amount"]:
		_show_hint("Too soft. Hold a little longer.", GOLD)
	return _kicked and _peak_charge >= step["amount"]

func _check_side_kick(_delta: float) -> bool:
	if _kicked and not _side_input:
		_show_hint("Hold left or right while you release.", GOLD)
	return _kicked and _side_input

func _check_aim_kick(_delta: float) -> bool:
	if _kicked and _peak_aim < 0.2:
		_show_hint("Move the aim point off centre before you release.", GOLD)
	return _kicked and _peak_aim >= 0.2

func _check_stop_ball(_delta: float) -> bool:
	return _did_ball_action("stop_ball") and _prev_ball_speed > 1.0

func _check_side_dribble(_delta: float) -> bool:
	return _did_ball_action("dribble") and absf(_move_input().x) > 0.2

func _check_flick(_delta: float) -> bool:
	var input := _move_input()
	return _did_ball_action("dribble") and absf(input.x) <= 0.2 and input.y > 0.2

func _check_latch(_delta: float) -> bool:
	return player.ball_latched

func _check_carry(_delta: float) -> bool:
	if player.ball_latched:
		_progress += _flat(player.global_position - _prev_pos).length()
	else:
		_show_hint("Latch the ball again to carry it.", GOLD)
	return _progress >= step["amount"]

func _check_unlatch(_delta: float) -> bool:
	if player.ball_latched:
		_progress = 1.0
	elif _progress == 0.0:
		_show_hint("Latch the ball first, then let go.", GOLD)
	return _progress > 0.0 and not player.ball_latched

func _check_pass(_delta: float) -> bool:
	return player._cooldowns["assist_pass"] > 0.0

func _check_tackle(_delta: float) -> bool:
	return player.tackle_active

func _check_steal(_delta: float) -> bool:
	return player.tackle_active and player.ball_latched


## True on the tick the server code accepted a stop/dribble (it starts the cooldown).
func _did_ball_action(button: String) -> bool:
	return player.aim_active and player._net[button] \
			and player._cooldowns["shoot"] > _prev_cooldown + 0.2

func _move_input() -> Vector2:
	return Vector2(player._net["mvx"], player._net["mvz"])


# ---------------------------------------------------------------- geometry

func _flat(v: Vector3) -> Vector3:
	return Vector3(v.x, 0.0, v.z)

func _at_ball_height(v: Vector3) -> Vector3:
	return Vector3(v.x, _center.y + 0.5, v.z)

func _at_player_height(v: Vector3) -> Vector3:
	return Vector3(v.x, _player_y, v.z)

func _start_pos() -> Vector3:
	return _at_player_height(_center - _fwd * 8.0)

func _penalty_pos() -> Vector3:
	return _at_ball_height(_enemy_goal.global_position - _fwd * 12.0)

func _in_front(distance: float) -> Vector3:
	var forward := Vector3.FORWARD.rotated(Vector3.UP, controller.look_yaw)
	return _at_ball_height(player.global_position + forward * distance)

func _on_floor(v: Vector3) -> Vector3:
	var query := PhysicsRayQueryParameters3D.create(v + Vector3.UP * 3.0, v + Vector3.DOWN * 10.0, 1)
	query.exclude = [player.get_rid()]
	var hit := player.get_world_3d().direct_space_state.intersect_ray(query)
	return hit["position"] + Vector3.UP * 0.1 if hit else Vector3(v.x, _center.y + 0.1, v.z)


# ---------------------------------------------------------------- markers + HUD

func _build_markers() -> void:
	_pointer = Label3D.new()
	_pointer.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_pointer.no_depth_test = true
	_pointer.fixed_size = true
	_pointer.pixel_size = 0.0015
	_pointer.font_size = 36
	_pointer.outline_size = 12
	_pointer.modulate = GOLD
	_pointer.visible = false
	add_child(_pointer)

	var torus := TorusMesh.new()
	torus.inner_radius = 1.4
	torus.outer_radius = 1.8
	var paint := StandardMaterial3D.new()
	paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	paint.albedo_color = Color("ffd43b")
	torus.material = paint
	_ring = MeshInstance3D.new()
	_ring.mesh = torus
	_ring.visible = false
	add_child(_ring)


func _target_of(target_name: String) -> Node3D:
	match target_name:
		"ball": return ball
		"ring": return _ring
		"enemy_goal": return _enemy_goal
		"own_goal": return _own_goal
		"dummy": return dummy
	return null


func _update_markers() -> void:
	var target_name: String = step.get("point_at", "")
	var target := _target_of(target_name)
	_ring.visible = target_name == "ring"
	_pointer.visible = is_instance_valid(target)
	if _pointer.visible:
		var height := 4.0 if target_name.ends_with("goal") else 3.0 if target_name == "dummy" else 2.2
		var bob := sin(Time.get_ticks_msec() / 200.0) * 0.15
		_pointer.text = POINTER_TEXT[target_name] + "\n▼"
		_pointer.global_position = target.global_position + Vector3.UP * (height + bob)


func _touch_buttons(action: String) -> Array:
	var ui := world.get_node_or_null("CanvasLayer/UI")
	if ui == null:
		return []
	return ui.find_children("*", "TouchScreenButton", true, false) \
			.filter(func(b): return b.action == action)


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 110
	add_child(layer)

	var width := minf(760.0, get_viewport().get_visible_rect().size.x - 240.0)
	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", Lessons.panel_style(Color(0.11, 0.13, 0.28, 0.85)))
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.offset_left = -width / 2.0
	panel.offset_right = width / 2.0
	panel.offset_top = 12.0
	layer.add_child(panel)

	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(column)
	_title_label = _make_label(column, 17, GOLD)
	_text_label = _make_label(column, 23, Color("fff5e6"))
	_bar = ProgressBar.new()
	_bar.show_percentage = false
	_bar.custom_minimum_size.y = 8
	_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bar.visible = false
	column.add_child(_bar)
	_hint_label = _make_label(column, 20, TURQUOISE)

	if _mobile:
		var button := Button.new()
		button.text = "Menu"
		button.position = Vector2(16, 16)
		button.custom_minimum_size = Vector2(96, 56)
		button.pressed.connect(_toggle_menu)
		layer.add_child(button)


func _make_label(parent: Control, size: int, color: Color) -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	parent.add_child(label)
	return label


func _refresh_hud() -> void:
	_title_label.text = "%s, step %d of %d%s" % [lesson["title"], step_index + 1,
		(lesson["steps"] as Array).size(), "" if _mobile else "   (Esc: menu)"]
	var text: String = step.get("mobile", step["text"]) if _mobile else step["text"]
	_text_label.text = text.format(_key_names())
	_hint_label.text = ""

	for button in _pulsing:
		button.self_modulate = Color.WHITE
	_pulsing = _touch_buttons(step["action"]) if _mobile and step.has("action") else []


## Turns {jump} etc. into whatever the player has that action bound to.
func _key_names() -> Dictionary:
	var names := {}
	for action in ["move_forward", "move_left", "move_back", "move_right", "jump", "sprint",
			"shoot", "dribble", "stop_ball", "ball_latch", "assist_pass", "tackle"]:
		var key := Settings.get_action_display_text(action)
		names[action] = "[%s]" % (key if key != "" and key != "None" else action.capitalize())
	return names


func _show_hint(text: String, color := TURQUOISE) -> void:
	_hint_label.text = text
	_hint_label.add_theme_color_override("font_color", color)
	_hint_time = 2.5


# ---------------------------------------------------------------- menus

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		_toggle_menu()
		get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:  # Android back
		_toggle_menu()


func _toggle_menu() -> void:
	if _menu:
		_close_menu()
	else:
		_open_menu("Paused", [["Resume", _close_menu], ["Skip this step", _skip_step],
			["Restart lesson", _play.bind(lesson_index)], ["Back to lessons", _leave]])


func _open_menu(heading: String, buttons: Array) -> void:
	get_tree().paused = true
	GameState.is_paused = true
	controller.set_paused(true)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

	_menu = CanvasLayer.new()
	_menu.layer = 130
	add_child(_menu)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_menu.add_child(center)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Lessons.panel_style())
	center.add_child(panel)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 12)
	panel.add_child(column)
	var title := _make_label(column, 28, GOLD)
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.text = heading
	for entry in buttons:
		var button := Button.new()
		button.text = entry[0]
		button.custom_minimum_size = Vector2(300, 56)
		button.add_theme_font_size_override("font_size", 22)
		button.pressed.connect(entry[1])
		column.add_child(button)


func _close_menu() -> void:
	if _menu:
		_menu.queue_free()
		_menu = null
	get_tree().paused = false
	GameState.is_paused = false
	controller.set_paused(false)
	if not _mobile:
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)


func _skip_step() -> void:
	_close_menu()
	if not step.is_empty():
		_next_step()


func _play(index: int) -> void:
	get_script().new().start(get_tree(), index)


func _leave() -> void:
	_show_title.call_deferred(get_tree())


func _show_title(tree: SceneTree) -> void:
	var title: Node = Engine.get_meta("tutorial_title")
	Engine.remove_meta("tutorial_title")
	tree.root.remove_child(world)
	world.queue_free()
	tree.root.add_child(title)  # same screen as before, so no login check again
	tree.current_scene = title
	title.call("_open_tutorial")


func _finish() -> void:
	step = {}
	Lessons.set_done(lesson["id"])
	_release_latches()
	_remove_dummy()
	_title_label.text = "%s%s" % [lesson["title"], "" if _mobile else "   (Esc: menu)"]
	_text_label.text = "Lesson complete. Keep practising, or open the menu."
	for button in _pulsing:
		button.self_modulate = Color.WHITE
	_pulsing = []
	_update_markers()

	var buttons := []
	if lesson_index + 1 < Lessons.LESSONS.size():
		buttons.append(["Next lesson", _play.bind(lesson_index + 1)])
	buttons.append(["Keep practising", _close_menu])
	buttons.append(["Back to lessons", _leave])
	_open_menu("Lesson complete", buttons)
