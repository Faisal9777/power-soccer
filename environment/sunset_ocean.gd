extends Node3D

## Visual-only sunset environment. Ocean settings are intentionally lightweight for mobile.
@export_group("Sky")
@export var top_color: Color = Color("#334a9a")
@export var mid_color: Color = Color("#bb4c78")
@export var horizon_color: Color = Color("#ff7d22")
@export var below_color: Color = Color("#1a3873")
@export var sun_color: Color = Color("#fff25a")
@export_range(0.005, 0.2, 0.001) var sun_size := 0.045
@export_range(0.0, 1.0, 0.01) var glow_amount := 0.6
@export_range(1.0, 32.0, 0.1) var glow_spread := 6.0

@export_group("Atmosphere")
@export_range(0.0, 0.1, 0.0001) var fog_density := 0.0018
@export_range(0.0, 1.0, 0.01) var fog_sky_affect := 0.8
@export var fog_depth_begin := 50.0
@export var fog_depth_end := 650.0

@export_group("Lighting")
@export_range(0.0, 2.0, 0.01) var background_energy := 1.0
@export_range(0.0, 2.0, 0.01) var ambient_light_energy := 0.55
@export_range(0.1, 2.0, 0.01) var tonemap_exposure := 1.0

@export_group("Ocean")
@export var ocean_color: Color = Color("032a58")           # deep sapphire-cobalt trough
@export var ocean_mid_color: Color = Color("056083")       # rich marine cerulean-teal slope
@export var crest_color: Color = Color("0edfc6")           # jewel-like translucent turquoise crest
@export var ocean_foam_color: Color = Color("ebfbff")      # crisp painted white foam
@export var ocean_foam_shadow: Color = Color("529cc8")     # cool marine-aqua foam shade
@export var ocean_sky_rose: Color = Color("c2618c")        # subtle sunset rose reflection
@export var ocean_sun_color: Color = Color("ffc238")       # molten amber-gold reflection
@export var ocean_sun_core: Color = Color("fff5b3")        # crisp golden-white glints
@export_range(0.0, 3.0, 0.01) var wave_speed := 0.62
@export_range(0.0, 5.0, 0.01) var wave_height := 1.55
@export_range(0.01, 0.3, 0.001) var wave_scale := 0.082
@export_range(0.0, 1.5, 0.01) var foam_amount := 0.78
@export_range(0.0, 2.0, 0.01) var sss_strength := 1.15
@export_range(10.0, 400.0, 1.0) var sun_path_width := 135.0
@export_range(0.0, 2.0, 0.01) var sun_intensity := 1.05
@export_range(10.0, 1000.0, 1.0) var horizon_fade_start := 360.0
@export_range(20.0, 1500.0, 1.0) var horizon_fade_end := 880.0
@export_range(0.5, 2.0, 0.01) var ocean_brightness := 1.00

@onready var _sun := $Sun as DirectionalLight3D
@onready var _ocean_material := $Ocean.material_override as ShaderMaterial

func _ready() -> void:
	if DisplayServer.get_name() == "headless" or OS.has_feature("dedicated_server"):
		queue_free()
		return
	_configure_world_environment()
	_configure_ocean()

func _process(_delta: float) -> void:
	if _ocean_material == null or _sun == null:
		return
	# DirectionalLight3D emits along its local -Z axis; the sun lies in +Z.
	_ocean_material.set_shader_parameter("sun_direction", _sun.global_transform.basis.z.normalized())

func _configure_ocean() -> void:
	if _ocean_material == null:
		push_warning("SunsetOcean requires its Ocean ShaderMaterial.")
		return
	_ocean_material.set_shader_parameter("ocean_color", ocean_color)
	_ocean_material.set_shader_parameter("mid_color", ocean_mid_color)
	_ocean_material.set_shader_parameter("crest_color", crest_color)
	_ocean_material.set_shader_parameter("foam_color", ocean_foam_color)
	_ocean_material.set_shader_parameter("foam_shadow", ocean_foam_shadow)
	_ocean_material.set_shader_parameter("sky_rose_color", ocean_sky_rose)
	_ocean_material.set_shader_parameter("horizon_color", horizon_color)
	_ocean_material.set_shader_parameter("sun_color", ocean_sun_color)
	_ocean_material.set_shader_parameter("sun_core_color", ocean_sun_core)
	_ocean_material.set_shader_parameter("wave_speed", wave_speed)
	_ocean_material.set_shader_parameter("wave_height", wave_height)
	_ocean_material.set_shader_parameter("wave_scale", wave_scale)
	_ocean_material.set_shader_parameter("foam_amount", foam_amount)
	_ocean_material.set_shader_parameter("sss_strength", sss_strength)
	_ocean_material.set_shader_parameter("sun_path_width", sun_path_width)
	_ocean_material.set_shader_parameter("sun_intensity", sun_intensity)
	_ocean_material.set_shader_parameter("horizon_fade_start", horizon_fade_start)
	_ocean_material.set_shader_parameter("horizon_fade_end", horizon_fade_end)
	_ocean_material.set_shader_parameter("brightness", ocean_brightness)
	_process(0.0)

func _configure_world_environment() -> void:
	var world_environment := get_parent().get_node_or_null("WorldEnvironment") as WorldEnvironment
	if world_environment == null:
		push_warning("SunsetOcean requires World/WorldEnvironment.")
		return

	var shader_material := ShaderMaterial.new()
	shader_material.shader = load("res://environment/sunset_sky.gdshader") as Shader
	shader_material.set_shader_parameter("top_color", top_color)
	shader_material.set_shader_parameter("mid_color", mid_color)
	shader_material.set_shader_parameter("horizon_color", horizon_color)
	shader_material.set_shader_parameter("below_color", below_color)
	shader_material.set_shader_parameter("sun_color", sun_color)
	shader_material.set_shader_parameter("sun_size", sun_size)
	shader_material.set_shader_parameter("glow_amount", glow_amount)
	shader_material.set_shader_parameter("glow_spread", glow_spread)

	var sky := Sky.new()
	sky.sky_material = shader_material
	# Automatic is the lowest-cost mode for this static procedural sky.
	sky.process_mode = Sky.PROCESS_MODE_AUTOMATIC

	var environment := world_environment.environment
	if environment == null:
		environment = Environment.new()
		world_environment.environment = environment
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.background_energy_multiplier = background_energy
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_energy = ambient_light_energy
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	# Filmic tonemapping is supported by the mobile renderer and adds no glow pass.
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.tonemap_exposure = tonemap_exposure
	environment.fog_enabled = true
	# Keep this identical to the shader horizon uniform to hide the future ocean seam.
	environment.fog_light_color = horizon_color
	environment.fog_light_energy = 1.0
	environment.fog_density = fog_density
	environment.fog_sky_affect = fog_sky_affect
	environment.fog_depth_begin = fog_depth_begin
	environment.fog_depth_end = fog_depth_end
