extends Control
## Lesson list. Each lesson expands to show what it teaches and a "Try it out" button.
## It builds itself from TutorialLessons.LESSONS, so new lessons appear automatically.

const Lessons := preload("res://scripts/tutorial/tutorial_lessons.gd")
const Director := preload("res://scripts/tutorial/tutorial_director.gd")

var _list: VBoxContainer
var _headers: Array[Button] = []
var _bodies: Array[Control] = []


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Lessons.panel_style())
	var vp := get_viewport_rect().size
	panel.custom_minimum_size = Vector2(minf(720.0, vp.x - 40.0), minf(620.0, vp.y - 40.0))
	center.add_child(panel)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 12)
	panel.add_child(column)

	var top := HBoxContainer.new()
	column.add_child(top)

	var title := Label.new()
	title.text = "Tutorial"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_size_override("font_size", 34)
	title.add_theme_color_override("font_color", Color("ffab45"))
	top.add_child(title)

	var close := Button.new()
	close.text = "Close"
	close.add_theme_font_size_override("font_size", 22)
	close.pressed.connect(hide)
	top.add_child(close)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(scroll)

	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 8)
	scroll.add_child(_list)


func open() -> void:
	_rebuild()
	show()


func _rebuild() -> void:
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_headers.clear()
	_bodies.clear()

	for i in Lessons.LESSONS.size():
		var lesson: Dictionary = Lessons.LESSONS[i]

		var header := Button.new()
		header.text = lesson["title"] + ("   ✓" if Lessons.is_done(lesson["id"]) else "")
		header.alignment = HORIZONTAL_ALIGNMENT_LEFT
		header.custom_minimum_size.y = 58
		header.mouse_filter = Control.MOUSE_FILTER_PASS  # lets touch drag scroll the list
		header.add_theme_font_size_override("font_size", 24)
		header.pressed.connect(_toggle.bind(i))
		_list.add_child(header)
		_headers.append(header)

		var body := VBoxContainer.new()
		body.visible = false
		body.add_theme_constant_override("separation", 10)
		_list.add_child(body)
		_bodies.append(body)

		var about := Label.new()
		about.text = lesson["about"]
		about.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		about.add_theme_font_size_override("font_size", 20)
		body.add_child(about)

		var play := Button.new()
		play.text = "Try it out"
		play.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		play.custom_minimum_size = Vector2(200, 52)
		play.mouse_filter = Control.MOUSE_FILTER_PASS
		play.add_theme_font_size_override("font_size", 22)
		play.add_theme_color_override("font_color", Color("28f2d8"))
		play.pressed.connect(_play.bind(i))
		body.add_child(play)


func _toggle(index: int) -> void:
	var open_it := not _bodies[index].visible
	for i in _bodies.size():
		_bodies[i].visible = open_it and i == index


func _play(index: int) -> void:
	hide()
	Director.new().start(get_tree(), index)
