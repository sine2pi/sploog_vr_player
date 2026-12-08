extends Node3D

const SUBTITLES_SCRIPT := preload("res://addons/rubonnek.subtitles_importer/subtitles.gd")
const SETTINGS_PATH := "user://vr_player.ini"
const VIDEO_EXTENSIONS := ["mp4", "mov", "m4v"]
const STEREO_NAMES := ["Monoscopic", "Side by side", "Over under"]
const ALPHA_NAMES := ["No alpha", "Alpha below", "Alpha right", "DeoVR corners", "External XALPHA"]
const MENU_ROWS := 6
const BROWSER_COLUMNS := 3
const SEARCH_CHARACTERS := "abcdefghijklmnopqrstuvwxyz0123456789 -_."

@export var default_library_path := r"C:\Users\sin2pi\Videos\vids"
@export var prefer_web_library := true
@export var web_library_url := "http://localhost/deovr.php"
@export_dir var web_document_root := r"C:\wamp64\www"
@export_range(0, 2) var stereo_mode := 1
@export_range(0, 4) var alpha_mode := 0
@export_range(-0.05, 0.05, 0.001) var convergence_offset := 0.0
@export var left_eye_offset := Vector2.ZERO
@export var right_eye_offset := Vector2.ZERO
@export var swap_stereo_eyes := false
@export_range(0.0, 4.0, 0.1) var external_alpha_multiplier := 2.0
@export_range(0.1, 1.0, 0.01) var deovr_pack_scale := 0.4
@export_range(0.0, 512.0, 1.0) var deovr_padding_px := 0.0
@export_range(0.7, 2.5, 0.05) var view_zoom := 1.0
@export_range(-0.15, 0.15, 0.005) var screen_height_offset := 0.0
@export var menu_distance := 2.0

@onready var xr_origin: XROrigin3D = $XROrigin3D
@onready var xr_camera: XRCamera3D = $XROrigin3D/XRCamera3D
@onready var left_controller: XRController3D = $XROrigin3D/LeftController
@onready var right_controller: XRController3D = $XROrigin3D/RightController

var video_player: VideoStreamPlayer
var alpha_player: VideoStreamPlayer
var preview_player: VideoStreamPlayer
var shader_material: ShaderMaterial
var screen_pivot: Node3D
var screen: MeshInstance3D
var menu_root: Node3D
var menu_viewport: SubViewport
var menu_grid: GridContainer
var path_label: Label
var search_label: Label
var status_label: Label
var menu_cards: Array[Dictionary] = []
var catalog_request: HTTPRequest
var detail_request: HTTPRequest
var preview_request: HTTPRequest
var thumbnail_requests: Array[HTTPRequest] = []
var thumbnail_request_urls: PackedStringArray = PackedStringArray()
var thumbnail_cache: Dictionary = {}
var placeholder_texture: Texture2D

const DECODER_NAME := "Media Foundation"
var openxr_interface: XRInterface
var passthrough_active := false
var active_texture: Texture2D
var active_alpha_texture: Texture2D
var playback_path := ""
var pending_playback_path := ""
var playback_loading := false
var external_alpha_path := ""
var alpha_sync_elapsed := 0.0
var playback_paused := false
var current_directory := ""
var browser_entries: Array[Dictionary] = []
var web_catalog_entries: Array[Dictionary] = []
var browser_source_entries: Array[Dictionary] = []
var search_index: Dictionary = {}
var search_index_loaded := false
var search_active := false
var search_query := ""
var keyboard_root: Node3D
var keyboard_label: Label
var keyboard_keys: Array[Dictionary] = []
var keyboard_cursor_row := 0
var keyboard_cursor_column := 0
var selected_index := 0
var menu_open := true
var using_web_library := false
var web_catalog_loading := false
var web_parts_title := ""
var requested_web_item := -1
var requested_web_part := -1
var preview_entry_index := -1
var volume_db := -6.0
var scrubber_root: Node3D
var scrubber_progress: ProgressBar
var scrubber_label: Label
var subtitle_root: Node3D
var subtitle_label: Label
var subtitles: Resource
var subtitle_path := ""
var subtitles_enabled := true
var phonon_speaker: Node
var tts_audio_player: AudioStreamPlayer
var subtitle_tts_enabled := false
var phonon_loaded := false
var phonon_load_started := false
var phonon_status := "OFF"
var phonon_voice := "Zoey"
var phonon_voices: PackedStringArray = PackedStringArray()
var phonon_notice_until := 0
var last_spoken_subtitle := ""
const TTS_MUTE_VOLUME_DB := -80.0
var left_grip_held := false
var right_grip_held := false
var drag_start_controller_basis := Basis()
var drag_start_screen_basis := Basis()
var last_stick_values := {
	&"left": Vector2.ZERO,
	&"right": Vector2.ZERO,
}

func _ready() -> void:
	_initialize_openxr()
	_create_video_screen()
	_create_menu()
	_create_virtual_keyboard()
	_create_scrubber()
	_create_subtitle_tts()
	_create_subtitles()
	_connect_controller_input()
	_load_settings()
	_apply_settings()
	_create_http_clients()
	if prefer_web_library:
		_load_web_catalog()
	else:
		_refresh_browser()
	_recenter_menu()
	_update_menu()
	_handle_user_arguments()

func _process(delta: float) -> void:
	_update_video_texture()
	_update_preview_texture()
	_update_status()
	_update_scrubber()
	_update_subtitles()
	_sync_external_alpha(delta)
	_update_orientation_drag()
	_process_thumbsticks()

func _initialize_openxr() -> void:
	openxr_interface = XRServer.find_interface("OpenXR")
	if openxr_interface == null:
		_show_startup_warning("OpenXR is unavailable. Running in desktop preview mode.")
		return
	if not openxr_interface.is_initialized() and not openxr_interface.initialize():
		_show_startup_warning("OpenXR could not start. Launch SteamVR and reconnect the headset.")
		return

	get_viewport().use_xr = true
	get_viewport().transparent_bg = false
	get_viewport().physics_object_picking = false
	openxr_interface.environment_blend_mode = XRInterface.XR_ENV_BLEND_MODE_OPAQUE
	print(
		"OpenXR started with ",
		openxr_interface.get_name(),
		"; blend modes: ",
		openxr_interface.get_supported_environment_blend_modes()
	)

func _create_video_screen() -> void:
	video_player = VideoStreamPlayer.new()
	video_player.name = "VideoDecoder"
	video_player.visible = false
	video_player.expand = true
	video_player.loop = false
	_apply_tts_video_volume()
	add_child(video_player)

	alpha_player = VideoStreamPlayer.new()
	alpha_player.name = "ExternalAlphaDecoder"
	alpha_player.visible = false
	alpha_player.expand = true
	alpha_player.loop = false
	alpha_player.volume_db = -80.0
	add_child(alpha_player)

	preview_player = VideoStreamPlayer.new()
	preview_player.name = "PreviewDecoder"
	preview_player.visible = false
	preview_player.expand = true
	preview_player.loop = true
	preview_player.volume_db = -80.0
	add_child(preview_player)

	shader_material = ShaderMaterial.new()
	shader_material.shader = load("res://vr_sbs.gdshader")
	shader_material.set_shader_parameter("video_tex", PlaceholderTexture2D.new())
	shader_material.set_shader_parameter("alpha_tex", PlaceholderTexture2D.new())

	screen_pivot = Node3D.new()
	screen_pivot.name = "ScreenPivot"
	add_child(screen_pivot)

	var sphere := SphereMesh.new()
	sphere.radius = 5.0
	sphere.height = 10.0
	sphere.is_hemisphere = true
	sphere.radial_segments = 96
	sphere.rings = 48
	sphere.material = shader_material

	screen = MeshInstance3D.new()
	screen.name = "VR180Screen"
	screen.mesh = sphere
	screen.rotation_degrees = Vector3(90.0, 180.0, 0.0)
	screen.visible = false
	screen_pivot.add_child(screen)

	video_player.finished.connect(_on_video_finished)
	_update_video_texture()

func _create_menu() -> void:
	menu_root = Node3D.new()
	menu_root.name = "VRMenu"
	add_child(menu_root)

	menu_viewport = SubViewport.new()
	menu_viewport.size = Vector2i(1680, 1080)
	menu_viewport.disable_3d = true
	menu_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	menu_viewport.transparent_bg = false
	menu_viewport.size_2d_override = menu_viewport.size
	menu_viewport.size_2d_override_stretch = true
	add_child(menu_viewport)

	var background := ColorRect.new()
	background.color = Color(0.018, 0.025, 0.04, 1.0)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_viewport.add_child(background)

	var page := MarginContainer.new()
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.add_theme_constant_override("margin_left", 42)
	page.add_theme_constant_override("margin_right", 42)
	page.add_theme_constant_override("margin_top", 30)
	page.add_theme_constant_override("margin_bottom", 24)
	background.add_child(page)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 14)
	page.add_child(column)

	var title := Label.new()
	title.text = "VR VIDEO LIBRARY"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 44)
	title.add_theme_color_override("font_color", Color(0.95, 0.86, 0.58))
	column.add_child(title)

	path_label = Label.new()
	path_label.text = "Loading library..."
	path_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	path_label.clip_text = true
	path_label.custom_minimum_size.y = 34
	path_label.add_theme_font_size_override("font_size", 22)
	path_label.add_theme_color_override("font_color", Color(0.65, 0.75, 0.88))
	column.add_child(path_label)

	search_label = Label.new()
	search_label.text = "Press F or left A/X in the menu to search filenames"
	search_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	search_label.clip_text = true
	search_label.custom_minimum_size.y = 44
	search_label.add_theme_font_size_override("font_size", 25)
	search_label.add_theme_color_override("font_color", Color(0.55, 0.72, 0.88))
	column.add_child(search_label)

	menu_grid = GridContainer.new()
	menu_grid.columns = BROWSER_COLUMNS
	menu_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	menu_grid.add_theme_constant_override("h_separation", 18)
	menu_grid.add_theme_constant_override("v_separation", 16)
	column.add_child(menu_grid)

	placeholder_texture = _create_placeholder_texture()
	for card_index in MENU_ROWS:
		menu_cards.append(_create_browser_card(card_index))

	status_label = Label.new()
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.custom_minimum_size.y = 74
	status_label.add_theme_font_size_override("font_size", 18)
	status_label.add_theme_color_override("font_color", Color(0.67, 0.76, 0.88))
	column.add_child(status_label)

	var quad_material := StandardMaterial3D.new()
	quad_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	quad_material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	quad_material.albedo_texture = menu_viewport.get_texture()

	var quad := QuadMesh.new()
	quad.size = Vector2(4.0, 2.571428571)
	var browser_panel := MeshInstance3D.new()
	browser_panel.name = "BrowserPanel"
	browser_panel.mesh = quad
	browser_panel.material_override = quad_material
	menu_root.add_child(browser_panel)

func _create_browser_card(card_index: int) -> Dictionary:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.custom_minimum_size = Vector2(500.0, 300.0)
	menu_grid.add_child(panel)

	var panel_box := StyleBoxFlat.new()
	panel_box.bg_color = Color(0.045, 0.06, 0.09, 1.0)
	panel_box.border_width_left = 4
	panel_box.border_width_right = 4
	panel_box.border_width_top = 4
	panel_box.border_width_bottom = 4
	panel_box.border_color = Color(0.16, 0.23, 0.32)
	panel_box.corner_radius_top_left = 12
	panel_box.corner_radius_top_right = 12
	panel_box.corner_radius_bottom_left = 12
	panel_box.corner_radius_bottom_right = 12
	panel.add_theme_stylebox_override("panel", panel_box)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	panel.add_child(margin)

	var card_column := VBoxContainer.new()
	card_column.add_theme_constant_override("separation", 8)
	margin.add_child(card_column)

	var image := TextureRect.new()
	image.texture = placeholder_texture
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	image.custom_minimum_size = Vector2(0.0, 185.0)
	image.size_flags_vertical = Control.SIZE_EXPAND_FILL
	card_column.add_child(image)

	var title := Label.new()
	title.text = ""
	title.clip_text = true
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	title.max_lines_visible = 2
	title.custom_minimum_size.y = 52
	title.add_theme_font_size_override("font_size", 21)
	title.add_theme_color_override("font_color", Color(0.94, 0.96, 1.0))
	card_column.add_child(title)

	var meta := Label.new()
	meta.text = ""
	meta.clip_text = true
	meta.add_theme_font_size_override("font_size", 17)
	meta.add_theme_color_override("font_color", Color(0.55, 0.72, 0.88))
	card_column.add_child(meta)

	return {
		"index": card_index,
		"panel": panel,
		"style": panel_box,
		"image": image,
		"title": title,
		"meta": meta,
		"entry_index": -1,
	}

func _create_scrubber() -> void:
	scrubber_root = Node3D.new()
	scrubber_root.name = "PauseScrubber"
	scrubber_root.position = Vector3(0.0, -0.72, -1.5)
	scrubber_root.visible = false
	xr_camera.add_child(scrubber_root)

	var viewport := SubViewport.new()
	viewport.size = Vector2i(1280, 180)
	viewport.disable_3d = true
	viewport.transparent_bg = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	scrubber_root.add_child(viewport)

	var panel := PanelContainer.new()
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.015, 0.02, 0.03, 0.92)
	panel_style.border_color = Color(0.32, 0.46, 0.58, 0.9)
	panel_style.border_width_left = 3
	panel_style.border_width_right = 3
	panel_style.border_width_top = 3
	panel_style.border_width_bottom = 3
	panel_style.corner_radius_top_left = 18
	panel_style.corner_radius_top_right = 18
	panel_style.corner_radius_bottom_left = 18
	panel_style.corner_radius_bottom_right = 18
	panel.add_theme_stylebox_override("panel", panel_style)
	viewport.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 30)
	margin.add_theme_constant_override("margin_right", 30)
	margin.add_theme_constant_override("margin_top", 18)
	margin.add_theme_constant_override("margin_bottom", 18)
	panel.add_child(margin)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 12)
	margin.add_child(column)

	scrubber_label = Label.new()
	scrubber_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	scrubber_label.add_theme_font_size_override("font_size", 25)
	scrubber_label.add_theme_color_override("font_color", Color(0.93, 0.97, 1.0))
	column.add_child(scrubber_label)

	scrubber_progress = ProgressBar.new()
	scrubber_progress.custom_minimum_size.y = 34
	scrubber_progress.show_percentage = false
	var progress_background := StyleBoxFlat.new()
	progress_background.bg_color = Color(0.07, 0.10, 0.14)
	progress_background.corner_radius_top_left = 9
	progress_background.corner_radius_top_right = 9
	progress_background.corner_radius_bottom_left = 9
	progress_background.corner_radius_bottom_right = 9
	scrubber_progress.add_theme_stylebox_override("background", progress_background)
	var progress_fill := progress_background.duplicate()
	progress_fill.bg_color = Color(0.28, 0.68, 0.96)
	scrubber_progress.add_theme_stylebox_override("fill", progress_fill)
	column.add_child(scrubber_progress)

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	material.albedo_texture = viewport.get_texture()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA

	var quad := QuadMesh.new()
	quad.size = Vector2(2.4, 0.3375)
	var mesh := MeshInstance3D.new()
	mesh.mesh = quad
	mesh.material_override = material
	scrubber_root.add_child(mesh)

func _create_virtual_keyboard() -> void:
	keyboard_root = Node3D.new()
	keyboard_root.name = "SearchKeyboard"
	keyboard_root.position = Vector3(0.0, -2.0, 0.08)
	keyboard_root.visible = false
	menu_root.add_child(keyboard_root)

	var viewport := SubViewport.new()
	viewport.size = Vector2i(1440, 560)
	viewport.disable_3d = true
	viewport.transparent_bg = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	keyboard_root.add_child(viewport)

	var background := PanelContainer.new()
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var background_style := StyleBoxFlat.new()
	background_style.bg_color = Color(0.015, 0.022, 0.035, 0.96)
	background_style.border_color = Color(0.36, 0.5, 0.62, 0.95)
	background_style.border_width_left = 3
	background_style.border_width_right = 3
	background_style.border_width_top = 3
	background_style.border_width_bottom = 3
	background_style.corner_radius_top_left = 18
	background_style.corner_radius_top_right = 18
	background_style.corner_radius_bottom_left = 18
	background_style.corner_radius_bottom_right = 18
	background.add_theme_stylebox_override("panel", background_style)
	viewport.add_child(background)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 34)
	margin.add_theme_constant_override("margin_right", 34)
	margin.add_theme_constant_override("margin_top", 22)
	margin.add_theme_constant_override("margin_bottom", 22)
	background.add_child(margin)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	margin.add_child(column)

	keyboard_label = Label.new()
	keyboard_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	keyboard_label.custom_minimum_size.y = 48
	keyboard_label.add_theme_font_size_override("font_size", 27)
	keyboard_label.add_theme_color_override("font_color", Color(0.95, 0.87, 0.55))
	column.add_child(keyboard_label)

	var rows: Array[Array] = [
		["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
		["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"],
		["A", "S", "D", "F", "G", "H", "J", "K", "L"],
		["Z", "X", "C", "V", "B", "N", "M", "-", "_", "."],
		["SPACE", "BACK", "CLEAR", "DONE"],
	]
	for row_index in rows.size():
		var row := HBoxContainer.new()
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_theme_constant_override("separation", 9)
		column.add_child(row)
		for column_index in rows[row_index].size():
			var key_text := str(rows[row_index][column_index])
			var key := Button.new()
			key.text = key_text
			key.focus_mode = Control.FOCUS_NONE
			key.custom_minimum_size = Vector2(
				350.0 if key_text == "SPACE" else 170.0 if key_text in ["BACK", "CLEAR", "DONE"] else 108.0,
				72.0
			)
			key.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			key.add_theme_font_size_override("font_size", 27)
			var normal := StyleBoxFlat.new()
			normal.bg_color = Color(0.09, 0.13, 0.18)
			normal.border_color = Color(0.23, 0.34, 0.46)
			normal.border_width_left = 2
			normal.border_width_right = 2
			normal.border_width_top = 2
			normal.border_width_bottom = 2
			normal.corner_radius_top_left = 10
			normal.corner_radius_top_right = 10
			normal.corner_radius_bottom_left = 10
			normal.corner_radius_bottom_right = 10
			key.add_theme_stylebox_override("normal", normal)
			key.add_theme_stylebox_override("hover", normal.duplicate())
			key.add_theme_stylebox_override("pressed", normal.duplicate())
			row.add_child(key)
			keyboard_keys.append({
				"row": row_index,
				"column": column_index,
				"text": key_text,
				"button": key,
				"style": normal,
				"hover_style": key.get_theme_stylebox("hover"),
				"pressed_style": key.get_theme_stylebox("pressed"),
			})

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	material.albedo_texture = viewport.get_texture()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA

	var quad := QuadMesh.new()
	quad.size = Vector2(4.0, 1.555555556)
	var mesh := MeshInstance3D.new()
	mesh.mesh = quad
	mesh.material_override = material
	keyboard_root.add_child(mesh)
	_update_keyboard_selection()

func _create_subtitles() -> void:
	subtitle_root = Node3D.new()
	subtitle_root.name = "SubtitleOverlay"
	subtitle_root.position = Vector3(0.0, -0.48, -1.25)
	subtitle_root.visible = false
	xr_camera.add_child(subtitle_root)

	var viewport := SubViewport.new()
	viewport.size = Vector2i(1600, 220)
	viewport.disable_3d = true
	viewport.transparent_bg = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	subtitle_root.add_child(viewport)

	var panel := PanelContainer.new()
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.0, 0.0, 0.0, 0.72)
	panel_style.border_color = Color(0.15, 0.2, 0.28, 0.8)
	panel_style.border_width_left = 2
	panel_style.border_width_right = 2
	panel_style.border_width_top = 2
	panel_style.border_width_bottom = 2
	panel_style.corner_radius_top_left = 14
	panel_style.corner_radius_top_right = 14
	panel_style.corner_radius_bottom_left = 14
	panel_style.corner_radius_bottom_right = 14
	panel.add_theme_stylebox_override("panel", panel_style)
	viewport.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 18)
	margin.add_theme_constant_override("margin_bottom", 18)
	panel.add_child(margin)

	subtitle_label = Label.new()
	subtitle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	subtitle_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	subtitle_label.max_lines_visible = 3
	subtitle_label.add_theme_font_size_override("font_size", 39)
	subtitle_label.add_theme_color_override("font_color", Color.WHITE)
	subtitle_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	subtitle_label.add_theme_constant_override("shadow_offset_x", 3)
	subtitle_label.add_theme_constant_override("shadow_offset_y", 3)
	margin.add_child(subtitle_label)

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	material.albedo_texture = viewport.get_texture()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA

	var quad := QuadMesh.new()
	quad.size = Vector2(2.8, 0.385)
	var mesh := MeshInstance3D.new()
	mesh.mesh = quad
	mesh.material_override = material
	subtitle_root.add_child(mesh)

func _create_subtitle_tts() -> void:
	tts_audio_player = AudioStreamPlayer.new()
	tts_audio_player.name = "SubtitleVoice"
	tts_audio_player.volume_db = 0.0
	add_child(tts_audio_player)

	if not ClassDB.class_exists("PhononSpeaker"):
		return
	phonon_speaker = ClassDB.instantiate("PhononSpeaker")
	phonon_speaker.name = "PhononTTS"
	phonon_speaker.set("player", NodePath("../SubtitleVoice"))
	phonon_speaker.set("model", _find_phonon_model_path())
	phonon_speaker.set("quant", "q8")
	phonon_speaker.set("language", "en")
	phonon_speaker.set("voice", phonon_voice)
	phonon_speaker.connect("loaded", _on_phonon_loaded)
	phonon_speaker.connect("load_failed", _on_phonon_load_failed)
	phonon_speaker.connect("started", _on_phonon_started)
	phonon_speaker.connect("finished", _on_phonon_finished)
	phonon_speaker.connect("error", _on_phonon_error)
	add_child(phonon_speaker)

func _find_phonon_model_path() -> String:
	var executable_dir := OS.get_executable_path().get_base_dir()
	var candidates: Array[String] = [
		executable_dir.path_join("phonon-31m-en"),
		executable_dir.path_join("addons").path_join("phonon-31m-en"),
		ProjectSettings.globalize_path("res://addons/phonon-31m-en"),
		ProjectSettings.globalize_path("user://phonon-31m-en"),
	]
	for candidate in candidates:
		var normalized := candidate.replace("\\", "/")
		if FileAccess.file_exists(normalized.path_join("config.json")) \
				and FileAccess.file_exists(normalized.path_join("model.q8.gguf")):
			print("Using local Phonon model: ", normalized)
			return normalized
	push_error("No usable Phonon model folder was found.")
	return candidates[0]

func _create_placeholder_texture() -> Texture2D:
	var gradient := Gradient.new()
	gradient.colors = PackedColorArray([
		Color(0.08, 0.12, 0.18),
		Color(0.025, 0.04, 0.07),
	])
	gradient.offsets = PackedFloat32Array([0.0, 1.0])
	var texture := GradientTexture2D.new()
	texture.width = 640
	texture.height = 360
	texture.gradient = gradient
	texture.fill_from = Vector2.ZERO
	texture.fill_to = Vector2(1.0, 1.0)
	return texture

func _create_http_clients() -> void:
	catalog_request = HTTPRequest.new()
	catalog_request.name = "WebCatalogRequest"
	catalog_request.request_completed.connect(_on_web_catalog_completed)
	add_child(catalog_request)

	detail_request = HTTPRequest.new()
	detail_request.name = "WebDetailRequest"
	detail_request.request_completed.connect(_on_web_detail_completed)
	add_child(detail_request)

	preview_request = HTTPRequest.new()
	preview_request.name = "WebPreviewRequest"
	preview_request.request_completed.connect(_on_preview_detail_completed)
	add_child(preview_request)

	thumbnail_request_urls.resize(MENU_ROWS)
	for card_index in MENU_ROWS:
		var request := HTTPRequest.new()
		request.name = "ThumbnailRequest%d" % card_index
		request.download_chunk_size = 262144
		request.request_completed.connect(_on_thumbnail_completed.bind(card_index))
		add_child(request)
		thumbnail_requests.append(request)
		thumbnail_request_urls[card_index] = ""

func _load_web_catalog() -> void:
	using_web_library = true
	web_catalog_loading = true
	web_parts_title = ""
	_replace_browser_source([], true)
	selected_index = 0
	_update_menu()

	var error := catalog_request.request(web_library_url)
	if error != OK:
		_fallback_to_local_library("Could not start WAMP library request: %s" % error)

func _on_web_catalog_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	web_catalog_loading = false
	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		_fallback_to_local_library("WAMP catalog request failed (HTTP %d, result %d)." % [response_code, result])
		return

	var parsed = JSON.parse_string(body.get_string_from_utf8())
	if parsed is not Dictionary:
		_fallback_to_local_library("WAMP catalog returned invalid JSON.")
		return

	var entries: Array[Dictionary] = []
	var scenes = parsed.get("scenes", [])
	if scenes is Array:
		for scene in scenes:
			if scene is not Dictionary:
				continue
			var list = scene.get("list", [])
			if list is not Array:
				continue
			for item in list:
				if item is not Dictionary:
					continue
				var title := str(item.get("title", "Untitled"))
				var detail_url := _normalize_web_detail_url(str(item.get("video_url", "")))
				if detail_url.is_empty():
					continue
				entries.append({
					"name": title,
					"path": detail_url,
					"is_dir": false,
					"is_remote": true,
					"catalog_id": _catalog_id_from_url(detail_url),
					"duration": float(item.get("videoLength", 0.0)),
					"thumbnail": str(item.get("thumbnailUrl", "")),
					"search_text": title.to_lower(),
				})

	if entries.is_empty():
		_fallback_to_local_library("The WAMP catalog is empty.")
		return

	web_catalog_entries = entries
	_replace_browser_source(entries, true)
	selected_index = 0
	print("Loaded ", entries.size(), " WAMP library entries from ", web_library_url)
	_update_menu()
	_request_queued_web_item()

func _request_queued_web_item() -> void:
	if requested_web_item < 0 or requested_web_item >= web_catalog_entries.size():
		return
	selected_index = requested_web_item
	_request_web_detail(web_catalog_entries[requested_web_item])
	requested_web_item = -1

func _normalize_web_detail_url(url: String) -> String:
	return url.replace("/deovr/", "/heresphere/")

func _catalog_id_from_url(url: String) -> String:
	return url.trim_suffix("/").get_file()

func _request_web_detail(entry: Dictionary) -> void:
	if detail_request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return
	var error := detail_request.request(str(entry.path))
	if error != OK:
		_show_error("Could not start WAMP video-detail request: %s" % error)

func _on_web_detail_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		_show_error("WAMP video-detail request failed (HTTP %d, result %d)." % [response_code, result])
		return

	var detail = JSON.parse_string(body.get_string_from_utf8())
	if detail is not Dictionary:
		_show_error("WAMP video detail returned invalid JSON.")
		return

	var media = detail.get("media", [])
	if media is not Array or media.is_empty():
		_show_error("WAMP video detail did not contain a media source.")
		return

	var part_entries: Array[Dictionary] = []
	var subtitle_url := ""
	var subtitle_tracks = detail.get("subtitles", [])
	if subtitle_tracks is Array:
		for track in subtitle_tracks:
			if track is Dictionary and not str(track.get("url", "")).is_empty():
				subtitle_url = str(track.url)
				break
	for media_item in media:
		if media_item is not Dictionary:
			continue
		var sources = media_item.get("sources", [])
		if sources is not Array or sources.is_empty():
			continue
		var first_source = sources[0]
		if first_source is not Dictionary:
			continue
		var source_url := str(first_source.get("url", ""))
		if source_url.is_empty():
			continue
		part_entries.append({
			"name": str(media_item.get("name", "Play video")),
			"path": source_url,
			"is_dir": false,
			"is_remote_media": true,
			"subtitle": subtitle_url,
		})

	if part_entries.is_empty():
		_show_error("WAMP video detail did not contain a playable URL.")
		return

	if part_entries.size() == 1:
		load_video(
			_resolve_web_media_path(str(part_entries[0].path)),
			_resolve_web_media_path(str(part_entries[0].get("subtitle", "")))
		)
		_toggle_menu(false)
		return

	web_parts_title = str(detail.get("title", "Video"))
	var entries: Array[Dictionary] = [{
		"name": ".. Back to WAMP library",
		"path": "",
		"is_dir": true,
		"is_web_back": true,
	}]
	entries.append_array(part_entries)
	_replace_browser_source(entries, true)
	selected_index = 1
	_update_menu()
	if requested_web_part >= 0 and requested_web_part < part_entries.size():
		var selected_part: Dictionary = part_entries[requested_web_part]
		requested_web_part = -1
		load_video(
			_resolve_web_media_path(str(selected_part.path)),
			_resolve_web_media_path(str(selected_part.get("subtitle", "")))
		)
		_toggle_menu(false)

func _request_selected_preview(entry_index: int) -> void:
	preview_player.stop()
	preview_player.stream = null
	preview_entry_index = -1
	if not menu_open or entry_index < 0 or entry_index >= browser_entries.size():
		return
	var entry: Dictionary = browser_entries[entry_index]
	var detail_url := str(entry.get("path", ""))
	if not bool(entry.get("is_remote", false)) or detail_url.is_empty():
		return

	preview_entry_index = entry_index
	if preview_request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		preview_request.cancel_request()
	preview_request.request(detail_url)

func _on_preview_detail_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	if not menu_open or result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		return
	var detail = JSON.parse_string(body.get_string_from_utf8())
	if detail is not Dictionary:
		return
	var preview_url := str(detail.get("thumbnailVideo", ""))
	if preview_url.is_empty():
		return
	var preview_path := _resolve_web_media_path(preview_url)
	if preview_path.is_empty() or not ClassDB.class_exists("NativeVideoStream"):
		return
	var stream := _load_native_video_stream(preview_path)
	if stream == null:
		return
	stream.set("output_mode", 0)
	preview_player.stream = stream
	preview_player.play()

func _update_preview_texture() -> void:
	if preview_entry_index < 0 or preview_player.stream == null:
		return
	var preview_texture := preview_player.get_video_texture()
	if preview_texture == null:
		return
	for card in menu_cards:
		if int(card.entry_index) == preview_entry_index:
			var image: TextureRect = card.image
			image.texture = preview_texture
			var meta: Label = card.meta
			if not meta.text.begins_with("PREVIEW  "):
				meta.text = "PREVIEW  " + meta.text
			return

func _on_thumbnail_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	card_index: int
) -> void:
	if card_index < 0 or card_index >= thumbnail_request_urls.size():
		return
	var url := thumbnail_request_urls[card_index]
	thumbnail_request_urls[card_index] = ""
	if url.is_empty() or result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		return
	var texture := _image_texture_from_bytes(body)
	if texture == null:
		return
	thumbnail_cache[url] = texture
	var image: TextureRect = menu_cards[card_index].image
	image.texture = texture

func _image_texture_from_bytes(body: PackedByteArray) -> Texture2D:
	var image := Image.new()
	var error := image.load_jpg_from_buffer(body)
	if error != OK:
		error = image.load_png_from_buffer(body)
	if error != OK:
		error = image.load_webp_from_buffer(body)
	if error != OK:
		return null
	return ImageTexture.create_from_image(image)

func _find_local_thumbnail(path: String) -> Texture2D:
	var stem := path.trim_suffix("." + path.get_extension())
	for extension in ["jpg", "jpeg", "png", "webp"]:
		var candidate: String = stem + "." + extension
		if FileAccess.file_exists(candidate):
			var cache_key: String = "file:" + candidate
			if thumbnail_cache.has(cache_key):
				return thumbnail_cache[cache_key]
			var image := Image.load_from_file(candidate)
			if image != null and not image.is_empty():
				var texture := ImageTexture.create_from_image(image)
				thumbnail_cache[cache_key] = texture
				return texture
	return null

func _resolve_web_media_path(url: String) -> String:
	var lower_url := url.to_lower()
	for prefix in ["http://localhost/", "http://127.0.0.1/", "https://localhost/", "https://127.0.0.1/"]:
		if lower_url.begins_with(prefix):
			var relative := url.substr(prefix.length()).split("?", false, 1)[0].uri_decode()
			var local_path := web_document_root.path_join(relative).replace("\\", "/")
			if FileAccess.file_exists(local_path):
				return local_path
			_show_error("Mapped WAMP video was not found: %s" % local_path)
			return ""
	return url

func _fallback_to_local_library(message: String) -> void:
	push_warning(message)
	using_web_library = false
	web_catalog_loading = false
	web_parts_title = ""
	_refresh_browser()
	_update_menu()

func _toggle_library_source() -> void:
	if using_web_library:
		using_web_library = false
		web_catalog_loading = false
		web_parts_title = ""
		_refresh_browser()
	else:
		_load_web_catalog()

func _connect_controller_input() -> void:
	left_controller.button_pressed.connect(_on_controller_button_pressed.bind(&"left"))
	left_controller.button_released.connect(_on_controller_button_released.bind(&"left"))
	right_controller.button_pressed.connect(_on_controller_button_pressed.bind(&"right"))
	right_controller.button_released.connect(_on_controller_button_released.bind(&"right"))

	left_controller.input_vector2_changed.connect(_on_left_stick_changed)
	right_controller.input_vector2_changed.connect(_on_right_stick_changed)
	left_controller.input_float_changed.connect(_on_grip_float_changed.bind(&"left"))
	right_controller.input_float_changed.connect(_on_grip_float_changed.bind(&"right"))

func _on_controller_button_pressed(action_name: StringName, hand: StringName) -> void:
	match action_name:
		&"trigger_click":
			if menu_open and search_active:
				_activate_keyboard_key()
			else:
				_select_current_entry()
		&"ax_button":
			if hand == &"left" and menu_open:
				_toggle_search()
			elif hand == &"left":
				_adjust_convergence(-0.002)
			else:
				_toggle_menu()
		&"by_button":
			if hand == &"left" and menu_open and not search_active:
				_toggle_subtitle_tts()
			elif hand == &"left":
				_adjust_convergence(0.002)
			else:
				_cycle_stereo_mode()
		&"primary_click":
			if menu_open:
				_toggle_subtitles()
			else:
				_toggle_pause()
		&"grip_click":
			if hand == &"right":
				_start_orientation_drag()
			elif not (menu_open and search_active):
				_recenter_screen()
		&"menu_button":
			_toggle_menu()

func _on_controller_button_released(action_name: StringName, hand: StringName) -> void:
	if hand == &"right" and action_name == &"grip_click":
		right_grip_held = false

func _on_grip_float_changed(action_name: StringName, value: float, hand: StringName) -> void:
	if action_name != &"grip":
		return
	var held := value >= 0.65
	if hand == &"left":
		if menu_open and search_active:
			if held and not left_grip_held:
				_backspace_search()
		elif held and not left_grip_held:
			_recenter_screen()
		left_grip_held = held
	else:
		if held and not right_grip_held:
			_start_orientation_drag()
		elif not held:
			right_grip_held = false

func _start_orientation_drag() -> void:
	if menu_open or playback_path.is_empty():
		return
	right_grip_held = true
	drag_start_controller_basis = right_controller.global_basis
	drag_start_screen_basis = screen_pivot.global_basis

func _update_orientation_drag() -> void:
	if not right_grip_held:
		return
	var controller_delta := right_controller.global_basis * drag_start_controller_basis.inverse()
	screen_pivot.global_basis = (controller_delta * drag_start_screen_basis).orthonormalized()

func _on_left_stick_changed(action_name: StringName, value: Vector2) -> void:
	_handle_stick_change(&"left", action_name, value)

func _on_right_stick_changed(action_name: StringName, value: Vector2) -> void:
	_handle_stick_change(&"right", action_name, value)

func _handle_stick_change(hand: StringName, action_name: StringName, value: Vector2) -> void:
	if action_name != &"primary":
		return

	last_stick_values[hand] = value

func _process_thumbsticks() -> void:
	for hand in [&"left", &"right"]:
		var value: Vector2 = last_stick_values[hand]
		if value.length() < 0.85:
			continue
		if hand == &"left":
			last_stick_values[hand] = Vector2.ZERO
		else:
			last_stick_values[hand] = Vector2.ZERO

		if menu_open:
			if search_active:
				if value.y > 0.5:
					_move_keyboard_cursor(0, -1)
				elif value.y < -0.5:
					_move_keyboard_cursor(0, 1)
				elif value.x > 0.5:
					_move_keyboard_cursor(1, 0)
				elif value.x < -0.5:
					_move_keyboard_cursor(-1, 0)
				continue
			var navigation_amount := MENU_ROWS if hand == &"right" else 1
			if value.y > 0.5:
				_move_selection(-navigation_amount)
			elif value.y < -0.5:
				_move_selection(navigation_amount)
			elif value.x > 0.5:
				_select_current_entry()
			elif value.x < -0.5:
				_go_to_parent_directory()
		elif value.x > 0.5:
			_seek(1.0 if playback_paused and hand == &"right" else 10.0)
		elif value.x < -0.5:
			_seek(-1.0 if playback_paused and hand == &"right" else -10.0)
		elif hand == &"right" and value.y > 0.5:
			_adjust_zoom(0.05)
		elif hand == &"right" and value.y < -0.5:
			_adjust_zoom(-0.05)
		elif right_grip_held and hand == &"left" and value.y > 0.5:
			_adjust_screen_height(0.005)
		elif right_grip_held and hand == &"left" and value.y < -0.5:
			_adjust_screen_height(-0.005)
		elif hand == &"left" and value.y > 0.5:
			_change_volume(2.0)
		elif hand == &"left" and value.y < -0.5:
			_change_volume(-2.0)

func _unhandled_input(event: InputEvent) -> void:
	if event is not InputEventKey or not event.pressed or event.echo:
		return

	if menu_open and search_active:
		if event.keycode == KEY_ESCAPE \
				or event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER:
			_toggle_search(false)
			return
		if event.keycode == KEY_BACKSPACE:
			_backspace_search()
			return
		var character := char(event.unicode).to_lower()
		if not character.is_empty() and SEARCH_CHARACTERS.contains(character):
			_append_search_text(character)
			return

	match event.keycode:
		KEY_F:
			_toggle_search()
		KEY_M, KEY_ESCAPE:
			_toggle_menu()
		KEY_ENTER, KEY_KP_ENTER:
			_select_current_entry()
		KEY_UP:
			_move_selection(-1)
		KEY_DOWN:
			_move_selection(1)
		KEY_PAGEUP:
			_move_selection(-MENU_ROWS)
		KEY_PAGEDOWN:
			_move_selection(MENU_ROWS)
		KEY_BACKSPACE:
			_go_to_parent_directory()
		KEY_SPACE:
			_toggle_pause()
		KEY_LEFT:
			_seek(-10.0)
		KEY_RIGHT:
			_seek(10.0)
		KEY_EQUAL, KEY_KP_ADD:
			_change_volume(2.0)
		KEY_MINUS, KEY_KP_SUBTRACT:
			_change_volume(-2.0)
		KEY_1:
			_set_stereo_mode(0)
		KEY_2:
			_set_stereo_mode(1)
		KEY_3:
			_set_stereo_mode(2)
		KEY_A:
			_cycle_alpha_mode()
		KEY_S:
			_toggle_swap_stereo_eyes()
		KEY_T:
			_reset_stereo_alignment()
		KEY_C:
			_adjust_stereo_alignment_from_keyboard(-1.0, event)
		KEY_V:
			_adjust_stereo_alignment_from_keyboard(1.0, event)
		KEY_Z:
			_adjust_zoom(-0.05)
		KEY_X:
			_adjust_zoom(0.05)
		KEY_U:
			_toggle_subtitles()
		KEY_P:
			_toggle_subtitle_tts()
		KEY_O:
			_cycle_tts_voice()
		KEY_G:
			_adjust_screen_height(0.005)
		KEY_H:
			_adjust_screen_height(-0.005)
		KEY_R:
			_recenter_screen()
		KEY_L:
			_toggle_library_source()

func _load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(SETTINGS_PATH) == OK:
		current_directory = str(config.get_value("library", "directory", ""))
		stereo_mode = int(config.get_value("video", "stereo_mode", stereo_mode))
		alpha_mode = int(config.get_value("video", "alpha_mode", alpha_mode))
		convergence_offset = float(config.get_value("video", "convergence_offset", convergence_offset))
		left_eye_offset = config.get_value("video", "left_eye_offset", left_eye_offset)
		right_eye_offset = config.get_value("video", "right_eye_offset", right_eye_offset)
		swap_stereo_eyes = bool(config.get_value("video", "swap_stereo_eyes", swap_stereo_eyes))
		view_zoom = float(config.get_value("video", "view_zoom", view_zoom))
		screen_height_offset = float(config.get_value("video", "screen_height_offset", screen_height_offset))
		external_alpha_multiplier = float(config.get_value("video", "external_alpha_multiplier", external_alpha_multiplier))
		deovr_pack_scale = float(config.get_value("video", "deovr_pack_scale", deovr_pack_scale))
		deovr_padding_px = float(config.get_value("video", "deovr_padding_px", deovr_padding_px))
		volume_db = float(config.get_value("video", "volume_db", volume_db))
		subtitles_enabled = bool(config.get_value("video", "subtitles_enabled", subtitles_enabled))
		phonon_voice = str(config.get_value("video", "phonon_voice", phonon_voice))

	if current_directory.is_empty() or not DirAccess.dir_exists_absolute(current_directory):
		current_directory = _find_default_library_directory()

func _save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value("library", "directory", current_directory)
	config.set_value("video", "stereo_mode", stereo_mode)
	config.set_value("video", "alpha_mode", alpha_mode)
	config.set_value("video", "convergence_offset", convergence_offset)
	config.set_value("video", "left_eye_offset", left_eye_offset)
	config.set_value("video", "right_eye_offset", right_eye_offset)
	config.set_value("video", "swap_stereo_eyes", swap_stereo_eyes)
	config.set_value("video", "view_zoom", view_zoom)
	config.set_value("video", "screen_height_offset", screen_height_offset)
	config.set_value("video", "external_alpha_multiplier", external_alpha_multiplier)
	config.set_value("video", "deovr_pack_scale", deovr_pack_scale)
	config.set_value("video", "deovr_padding_px", deovr_padding_px)
	config.set_value("video", "volume_db", volume_db)
	config.set_value("video", "subtitles_enabled", subtitles_enabled)
	config.set_value("video", "phonon_voice", phonon_voice)
	var error := config.save(SETTINGS_PATH)
	if error != OK:
		push_warning("Could not save VR player settings: %s" % error)

func _find_default_library_directory() -> String:
	var candidates: Array[String] = [
		default_library_path,
		OS.get_system_dir(OS.SYSTEM_DIR_MOVIES),
		OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS),
		OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS),
		"C:/",
	]
	for candidate in candidates:
		var normalized := candidate.replace("\\", "/").rstrip("/")
		if normalized.is_empty() and candidate.begins_with("/"):
			normalized = "/"
		elif normalized.ends_with(":"):
			normalized += "/"
		if not normalized.is_empty() and DirAccess.dir_exists_absolute(normalized):
			return normalized
	return "."

func _apply_settings() -> void:
	stereo_mode = clampi(stereo_mode, 0, 2)
	alpha_mode = clampi(alpha_mode, 0, 4)
	external_alpha_multiplier = clampf(external_alpha_multiplier, 0.0, 4.0)
	view_zoom = clampf(view_zoom, 0.7, 2.5)
	screen_height_offset = clampf(screen_height_offset, -0.15, 0.15)
	deovr_pack_scale = clampf(deovr_pack_scale, 0.1, 1.0)
	deovr_padding_px = clampf(deovr_padding_px, 0.0, 512.0)
	volume_db = clampf(volume_db, -60.0, 0.0)
	convergence_offset = clampf(convergence_offset, -0.05, 0.05)
	left_eye_offset = left_eye_offset.clamp(Vector2(-0.02, -0.02), Vector2(0.02, 0.02))
	right_eye_offset = right_eye_offset.clamp(Vector2(-0.02, -0.02), Vector2(0.02, 0.02))
	_apply_tts_video_volume()
	shader_material.set_shader_parameter("stereo_mode", stereo_mode)
	shader_material.set_shader_parameter("alpha_mode", alpha_mode)
	shader_material.set_shader_parameter("convergence_offset", convergence_offset)
	shader_material.set_shader_parameter("left_eye_offset", left_eye_offset)
	shader_material.set_shader_parameter("right_eye_offset", right_eye_offset)
	shader_material.set_shader_parameter("swap_stereo_eyes", swap_stereo_eyes)
	shader_material.set_shader_parameter("external_alpha_multiplier", external_alpha_multiplier)
	shader_material.set_shader_parameter("view_zoom", view_zoom)
	shader_material.set_shader_parameter("screen_height_offset", screen_height_offset)
	shader_material.set_shader_parameter("deovr_pack_scale", deovr_pack_scale)
	shader_material.set_shader_parameter("deovr_padding_px", deovr_padding_px)

func _refresh_browser() -> void:
	using_web_library = false
	web_parts_title = ""
	var entries: Array[Dictionary] = []
	selected_index = 0
	var directory := DirAccess.open(current_directory)
	if directory == null:
		_show_error("Cannot open directory: %s" % current_directory)
		return

	directory.list_dir_begin()
	var file_name := directory.get_next()
	while not file_name.is_empty():
		if not file_name.begins_with("."):
			var full_path := current_directory.path_join(file_name).replace("\\", "/")
			if directory.current_is_dir():
				entries.append({"name": file_name + "/", "path": full_path, "is_dir": true})
			elif file_name.get_extension().to_lower() in VIDEO_EXTENSIONS \
					and not file_name.get_basename().to_lower().contains("_xalpha"):
				entries.append({
					"name": file_name,
					"path": full_path,
					"is_dir": false,
					"search_text": file_name.to_lower(),
				})
		file_name = directory.get_next()
	directory.list_dir_end()

	entries.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			if a.is_dir != b.is_dir:
				return bool(a.is_dir)
			return str(a.name).naturalnocasecmp_to(str(b.name)) < 0
	)
	_replace_browser_source(entries, true)

func _replace_browser_source(entries: Array[Dictionary], reset_search: bool) -> void:
	browser_source_entries = entries.duplicate(true)
	if reset_search:
		search_active = false
		search_query = ""
		keyboard_cursor_row = 0
		keyboard_cursor_column = 0
	_apply_search_filter()

func _apply_search_filter() -> void:
	browser_entries.clear()
	var needle := search_query.strip_edges().to_lower()
	for entry in browser_source_entries:
		if needle.is_empty() or bool(entry.get("is_dir", false)):
			browser_entries.append(entry)
			continue
		var haystack := str(entry.get("search_text", entry.get("name", ""))).to_lower()
		var matches := true
		for word in needle.split(" ", false):
			if not haystack.contains(word):
				matches = false
				break
		if matches:
			browser_entries.append(entry)
	selected_index = clampi(selected_index, 0, maxi(browser_entries.size() - 1, 0))

func _ensure_search_index() -> void:
	if search_index_loaded:
		return
	search_index_loaded = true
	var database_path := web_document_root.path_join("videodb.json").replace("\\", "/")
	if not FileAccess.file_exists(database_path):
		push_warning("Search index not found at %s; filename search will use catalog titles." % database_path)
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(database_path))
	if parsed is not Dictionary:
		push_warning("Could not parse %s for filename search." % database_path)
		return
	for base_name: Variant in parsed:
		var data: Variant = parsed[base_name]
		if data is not Dictionary:
			continue
		var item: Dictionary = data
		var metadata: Dictionary = item.get("metadata", {})
		var search_parts: Array[String] = [
			str(base_name),
			str(metadata.get("title", "")),
		]
		for video: Variant in item.get("videos", []):
			if video is Dictionary:
				search_parts.append(str(video.get("file", "")))
		var searchable := " ".join(search_parts).to_lower()
		var raw_id: Variant = item.get("id", base_name)
		var item_id := str(int(raw_id)) if raw_id is int or raw_id is float else str(raw_id)
		search_index[item_id] = searchable
		search_index[str(base_name)] = searchable
	_apply_search_index()

func _apply_search_index() -> void:
	for entry_index in browser_source_entries.size():
		var entry: Dictionary = browser_source_entries[entry_index]
		var catalog_id := str(entry.get("catalog_id", ""))
		if search_index.has(catalog_id):
			entry["search_text"] = str(search_index[catalog_id])
			browser_source_entries[entry_index] = entry
	for entry_index in web_catalog_entries.size():
		var entry: Dictionary = web_catalog_entries[entry_index]
		var catalog_id := str(entry.get("catalog_id", ""))
		if search_index.has(catalog_id):
			entry["search_text"] = str(search_index[catalog_id])
			web_catalog_entries[entry_index] = entry
	_apply_search_filter()

func _toggle_search(force_state: Variant = null) -> void:
	if not menu_open or not web_parts_title.is_empty():
		return
	if using_web_library:
		_ensure_search_index()
	search_active = not search_active if force_state == null else bool(force_state)
	_update_keyboard_selection()
	_update_menu()

func _move_keyboard_cursor(column_delta: int, row_delta: int) -> void:
	var max_row := 0
	for entry in keyboard_keys:
		max_row = maxi(max_row, int(entry.row))
	keyboard_cursor_row = posmod(keyboard_cursor_row + row_delta, max_row + 1)
	var row_length := _keyboard_row_length(keyboard_cursor_row)
	keyboard_cursor_column = posmod(
		keyboard_cursor_column + column_delta,
		maxi(row_length, 1)
	)
	_update_keyboard_selection()

func _activate_keyboard_key() -> void:
	var text := _selected_keyboard_text()
	match text:
		"SPACE":
			_append_search_text(" ")
		"BACK":
			_backspace_search()
		"CLEAR":
			search_query = ""
			_apply_search_filter()
			_update_menu()
		"DONE":
			_toggle_search(false)
		_:
			_append_search_text(text.to_lower())

func _selected_keyboard_text() -> String:
	for entry in keyboard_keys:
		if int(entry.row) == keyboard_cursor_row and int(entry.column) == keyboard_cursor_column:
			return str(entry.text)
	keyboard_cursor_column = 0
	return str(keyboard_keys[0].text) if not keyboard_keys.is_empty() else ""

func _keyboard_row_length(row_index: int) -> int:
	var length := 0
	for entry in keyboard_keys:
		if int(entry.row) == row_index:
			length += 1
	return length

func _update_keyboard_selection() -> void:
	if keyboard_root == null:
		return
	keyboard_root.visible = menu_open and search_active
	keyboard_cursor_column = mini(keyboard_cursor_column, maxi(_keyboard_row_length(keyboard_cursor_row) - 1, 0))
	for entry in keyboard_keys:
		var selected := int(entry.row) == keyboard_cursor_row and int(entry.column) == keyboard_cursor_column
		var button: Button = entry.button
		button.disabled = false
		var style: StyleBoxFlat = entry.style
		style.bg_color = Color(0.26, 0.55, 0.72) if selected else Color(0.09, 0.13, 0.18)
		style.border_color = Color(1.0, 0.8, 0.28) if selected else Color(0.23, 0.34, 0.46)
		style.border_width_left = 5 if selected else 2
		style.border_width_right = 5 if selected else 2
		style.border_width_top = 5 if selected else 2
		style.border_width_bottom = 5 if selected else 2
	keyboard_label.text = "TYPE: %s" % search_query if keyboard_label != null else ""

func _append_search_text(text: String) -> void:
	search_query += text
	_apply_search_filter()
	_update_menu()

func _backspace_search() -> void:
	if search_query.is_empty():
		return
	search_query = search_query.left(search_query.length() - 1)
	_apply_search_filter()
	_update_menu()

func _move_selection(amount: int) -> void:
	if not menu_open or browser_entries.is_empty():
		return
	selected_index = clampi(selected_index + amount, 0, browser_entries.size() - 1)
	_update_menu()

func _select_current_entry() -> void:
	if not menu_open or browser_entries.is_empty():
		return
	var entry: Dictionary = browser_entries[selected_index]
	search_active = false
	if bool(entry.get("is_web_back", false)):
		_replace_browser_source(web_catalog_entries, true)
		web_parts_title = ""
		selected_index = 0
		_update_menu()
		return
	if bool(entry.get("is_remote", false)):
		_request_web_detail(entry)
		return
	if bool(entry.get("is_remote_media", false)):
		var local_path := _resolve_web_media_path(str(entry.path))
		if not local_path.is_empty():
			load_video(local_path, _resolve_web_media_path(str(entry.get("subtitle", ""))))
			_toggle_menu(false)
		return
	if entry.is_dir:
		current_directory = str(entry.path).replace("\\", "/")
		_refresh_browser()
		_save_settings()
		_update_menu()
	else:
		load_video(str(entry.path))
		_toggle_menu(false)

func _adjust_screen_height(amount: float) -> void:
	if playback_path.is_empty():
		return
	screen_height_offset = clampf(screen_height_offset + amount, -0.15, 0.15)
	_apply_settings()
	_save_settings()
	_update_menu()

func _go_to_parent_directory() -> void:
	if not menu_open:
		return
	if using_web_library and not web_parts_title.is_empty():
		_replace_browser_source(web_catalog_entries, true)
		web_parts_title = ""
		selected_index = 0
		_update_menu()
		return
	if using_web_library:
		return
	var parent := current_directory.get_base_dir()
	if parent.is_empty() or parent == current_directory:
		return
	current_directory = parent
	_refresh_browser()
	_save_settings()
	_update_menu()

func load_video(path: String, subtitle_override: String = "") -> void:
	path = path.replace("\\", "/")
	var is_remote := path.begins_with("http://") or path.begins_with("https://")
	if not is_remote and not FileAccess.file_exists(path):
		_show_error("Video not found: %s" % path)
		return

	_stop_playback()
	pending_playback_path = path
	subtitle_path = subtitle_override
	playback_loading = true
	call_deferred("_begin_pending_playback")

func _begin_pending_playback() -> void:
	if not playback_loading or pending_playback_path.is_empty():
		return
	await get_tree().process_frame
	await get_tree().process_frame
	var path := pending_playback_path
	pending_playback_path = ""
	playback_path = path
	playback_paused = false
	_configure_filename_video_mode(path)

	_play_with_native_video(path)
	_load_subtitles(path)
	playback_loading = false

	_recenter_screen()
	screen.visible = true
	_update_menu()

func _play_with_native_video(path: String) -> void:
	if not ClassDB.class_exists("NativeVideoStream"):
		_show_error("Native Video decoder is unavailable.")
		return

	var stream := _load_native_video_stream(path)
	if stream == null:
		_show_error("Media Foundation could not open video: %s" % path)
		return
	stream.set("output_mode", 0)
	video_player.stream = stream
	_apply_tts_video_volume()
	video_player.play()
	_start_external_alpha_player()
	print("Playing with ", DECODER_NAME, ": ", path)

func _load_native_video_stream(path: String) -> VideoStream:
	var stream := ResourceLoader.load(path, "VideoStream", ResourceLoader.CACHE_MODE_IGNORE)
	return stream as VideoStream

func _load_subtitles(video_path: String) -> void:
	subtitles = null
	if subtitle_path.is_empty():
		subtitle_path = _find_subtitle_for_video(video_path)
	if subtitle_path.is_empty() or not FileAccess.file_exists(subtitle_path):
		return
	var parsed: Resource = SUBTITLES_SCRIPT.new()
	var error: Error = parsed.call("load_from_file", subtitle_path, 25.0, true, true)
	if error != OK:
		push_warning("Could not parse subtitles %s: %s" % [subtitle_path, error])
		subtitle_path = ""
		return
	subtitles = parsed
	print("Loaded subtitles: ", subtitle_path)

func _find_subtitle_for_video(video_path: String) -> String:
	if video_path.begins_with("http://") or video_path.begins_with("https://"):
		return ""
	var directory := video_path.get_base_dir()
	var stem := video_path.get_file().get_basename()
	var stems: Array[String] = [stem]
	var part_suffix := RegEx.create_from_string("(?i)[-_](?:[a-z0-9]{1,2})$")
	var match := part_suffix.search(stem)
	if match != null:
		stems.append(stem.left(match.get_start()))
	for candidate_stem in stems:
		for extension in [".srt", ".en.srt", ".eng.srt", ".vtt", ".ass", ".ssa"]:
			var adjacent := directory.path_join(candidate_stem + extension).replace("\\", "/")
			if FileAccess.file_exists(adjacent):
				return adjacent
			var central := web_document_root.path_join("nfo").path_join(candidate_stem + extension).replace("\\", "/")
			if FileAccess.file_exists(central):
				return central
	return ""

func _stop_playback() -> void:
	video_player.stop()
	alpha_player.stop()
	_stop_subtitle_tts()
	tts_audio_player.stop()
	video_player.stream = null
	alpha_player.stream = null
	playback_loading = false
	pending_playback_path = ""
	playback_path = ""
	external_alpha_path = ""
	subtitles = null
	subtitle_path = ""
	alpha_sync_elapsed = 0.0
	active_texture = null
	active_alpha_texture = null
	screen.visible = false
	shader_material.set_shader_parameter("video_tex", PlaceholderTexture2D.new())
	shader_material.set_shader_parameter("alpha_tex", PlaceholderTexture2D.new())

func _toggle_pause() -> void:
	if playback_path.is_empty():
		return
	playback_paused = not playback_paused
	video_player.paused = playback_paused
	alpha_player.paused = playback_paused
	if playback_paused:
		_stop_current_tts_speech()
		phonon_status = "PAUSED" if subtitle_tts_enabled and phonon_loaded else phonon_status
	else:
		last_spoken_subtitle = ""
		phonon_status = "READY: " + phonon_voice if subtitle_tts_enabled and phonon_loaded else phonon_status
	_update_menu()

func _seek(seconds: float) -> void:
	if playback_path.is_empty():
		return
	var length := video_player.get_stream_length()
	if length <= 0.0:
		return
	var position := clampf(video_player.get_stream_position() + seconds, 0.0, length)
	video_player.set_stream_position(position)
	_stop_subtitle_tts()
	if alpha_player.stream != null:
		alpha_player.set_stream_position(position)

func _change_volume(amount_db: float) -> void:
	volume_db = clampf(volume_db + amount_db, -60.0, 0.0)
	_apply_tts_video_volume()
	_save_settings()
	_update_menu()

func _set_stereo_mode(value: int) -> void:
	stereo_mode = clampi(value, 0, 2)
	_apply_settings()
	_save_settings()
	_update_menu()

func _cycle_stereo_mode() -> void:
	_set_stereo_mode((stereo_mode + 1) % STEREO_NAMES.size())

func _cycle_alpha_mode() -> void:
	alpha_mode = (alpha_mode + 1) % ALPHA_NAMES.size()
	if alpha_mode == 4 and external_alpha_path.is_empty():
		_show_error("No companion _XALPHA video is loaded for this file.")
		alpha_mode = 0
	_apply_settings()
	shader_material.set_shader_parameter(
		"fisheye_projection",
		alpha_mode == 3 or (not playback_path.is_empty() and playback_path.to_lower().contains("fisheye"))
	)
	if not _set_passthrough(alpha_mode != 0):
		alpha_mode = 0
		_apply_settings()
	_save_settings()
	_update_menu()

func _configure_filename_video_mode(path: String) -> void:
	var name := path.get_file().get_basename().to_lower()
	external_alpha_path = _find_external_alpha_video(path)
	if name.contains("_alpha_right"):
		alpha_mode = 2
	elif name.contains("_alpha_below"):
		alpha_mode = 1
	elif name.contains("_alpha"):
		alpha_mode = 3
	elif not external_alpha_path.is_empty():
		alpha_mode = 4
	else:
		alpha_mode = 0

	shader_material.set_shader_parameter("alpha_mode", alpha_mode)
	shader_material.set_shader_parameter("fisheye_projection", alpha_mode == 3 or name.contains("fisheye"))
	if not _set_passthrough(alpha_mode != 0):
		alpha_mode = 0
		shader_material.set_shader_parameter("alpha_mode", alpha_mode)

func _find_external_alpha_video(path: String) -> String:
	if path.begins_with("http://") or path.begins_with("https://"):
		return ""
	var directory := path.get_base_dir()
	var basename := path.get_file().get_basename()
	if basename.to_lower().contains("_xalpha"):
		return ""
	for extension in VIDEO_EXTENSIONS:
		var candidate := directory.path_join(basename + "_XALPHA." + extension)
		if FileAccess.file_exists(candidate):
			return candidate.replace("\\", "/")
	return ""

func _start_external_alpha_player() -> void:
	if external_alpha_path.is_empty() or alpha_mode != 4:
		return
	if not ClassDB.class_exists("NativeVideoStream"):
		_show_error("Native Video decoder is unavailable for the _XALPHA companion video.")
		return
	var mask_stream := _load_native_video_stream(external_alpha_path)
	if mask_stream == null:
		_show_error("Media Foundation could not open the _XALPHA companion video.")
		return
	mask_stream.set("output_mode", 0)
	alpha_player.stream = mask_stream
	alpha_player.play()
	alpha_player.paused = playback_paused
	alpha_player.volume_db = -80.0
	print("Playing external alpha mask: ", external_alpha_path)

func _sync_external_alpha(delta: float) -> void:
	if alpha_player.stream == null or not video_player.is_playing():
		return
	alpha_sync_elapsed += delta
	if alpha_sync_elapsed < 0.5:
		return
	alpha_sync_elapsed = 0.0

	var main_position := video_player.get_stream_position()
	var mask_position := alpha_player.get_stream_position()
	if absf(main_position - mask_position) > 0.08:
		alpha_player.set_stream_position(minf(
			main_position,
			alpha_player.get_stream_length()
		))

func _set_passthrough(enabled: bool) -> bool:
	passthrough_active = false
	if not enabled:
		var htc_passthrough := Engine.get_singleton("HTCPassthrough")
		if htc_passthrough != null:
			htc_passthrough.call("set_enabled", false)
		get_viewport().transparent_bg = false
		if openxr_interface != null and openxr_interface.is_initialized():
			openxr_interface.environment_blend_mode = XRInterface.XR_ENV_BLEND_MODE_OPAQUE
		return true

	if openxr_interface == null or not openxr_interface.is_initialized():
		_show_error("Alpha video detected, but the Focus Vision/OpenXR passthrough session is not active.")
		return false

	var htc_passthrough := Engine.get_singleton("HTCPassthrough")
	if htc_passthrough == null or not bool(htc_passthrough.call("is_available")):
		_show_error("VIVE's XR_HTC_passthrough composition layer is not available.")
		return false

	htc_passthrough.call("set_enabled", true)
	get_viewport().transparent_bg = true
	passthrough_active = true
	print("VIVE camera passthrough enabled for alpha-packed video.")
	return true

func _adjust_convergence(amount: float) -> void:
	convergence_offset = clampf(convergence_offset + amount, -0.05, 0.05)
	_apply_settings()
	_save_settings()
	_update_menu()

func _adjust_eye_offset(left_eye: bool, amount: Vector2) -> void:
	if left_eye:
		left_eye_offset = (left_eye_offset + amount).clamp(
			Vector2(-0.02, -0.02),
			Vector2(0.02, 0.02)
		)
	else:
		right_eye_offset = (right_eye_offset + amount).clamp(
			Vector2(-0.02, -0.02),
			Vector2(0.02, 0.02)
		)
	_apply_settings()
	_save_settings()
	_update_menu()

func _adjust_stereo_alignment_from_keyboard(direction: float, event: InputEventKey) -> void:
	var amount := 0.001 * direction
	if event.alt_pressed and event.shift_pressed:
		_adjust_eye_offset(false, Vector2(0.0, amount))
	elif event.alt_pressed:
		_adjust_eye_offset(true, Vector2(0.0, amount))
	elif event.shift_pressed:
		_adjust_eye_offset(false, Vector2(amount, 0.0))
	elif event.ctrl_pressed:
		_adjust_eye_offset(true, Vector2(amount, 0.0))
	else:
		_adjust_convergence(0.002 * direction)

func _toggle_swap_stereo_eyes() -> void:
	swap_stereo_eyes = not swap_stereo_eyes
	_apply_settings()
	_save_settings()
	_update_menu()

func _reset_stereo_alignment() -> void:
	convergence_offset = 0.0
	left_eye_offset = Vector2.ZERO
	right_eye_offset = Vector2.ZERO
	swap_stereo_eyes = false
	_apply_settings()
	_save_settings()
	_update_menu()

func _adjust_zoom(amount: float) -> void:
	if playback_path.is_empty():
		return
	view_zoom = clampf(view_zoom + amount, 0.7, 2.5)
	_apply_settings()
	_save_settings()
	_update_menu()

func _toggle_menu(force_state: Variant = null) -> void:
	menu_open = not menu_open if force_state == null else bool(force_state)
	menu_root.visible = menu_open
	if not menu_open:
		search_active = false
	_update_keyboard_selection()
	if menu_open:
		_recenter_menu()
		_update_menu()
	else:
		if preview_request != null and preview_request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
			preview_request.cancel_request()
		preview_player.stop()
		preview_player.stream = null
		preview_entry_index = -1

func _recenter_menu() -> void:
	menu_root.global_position = xr_camera.to_global(Vector3(0.0, -0.05, -menu_distance))
	menu_root.rotation.y = xr_camera.global_rotation.y

func _recenter_screen() -> void:
	screen_pivot.global_position = xr_camera.global_position
	screen_pivot.global_basis = Basis(Vector3.UP, xr_camera.global_rotation.y)
	right_grip_held = false
	view_zoom = 1.0
	screen_height_offset = 0.0
	_apply_settings()
	_save_settings()

func _update_video_texture() -> void:
	var next_texture := video_player.get_video_texture()
	if next_texture != null and next_texture.get_width() > 0 and next_texture.get_height() > 0 \
			and next_texture != active_texture:
		active_texture = next_texture
		shader_material.set_shader_parameter("video_tex", next_texture)
		print("Video texture resolution: ", next_texture.get_size())
	var next_alpha_texture := alpha_player.get_video_texture() if alpha_player.stream != null else null
	if next_alpha_texture != null and next_alpha_texture.get_width() > 0 and next_alpha_texture.get_height() > 0 \
			and next_alpha_texture != active_alpha_texture:
		active_alpha_texture = next_alpha_texture
		shader_material.set_shader_parameter("alpha_tex", next_alpha_texture)
		print("External alpha texture resolution: ", next_alpha_texture.get_size())

func _on_video_finished() -> void:
	playback_paused = false
	screen.visible = false
	playback_path = ""
	_set_passthrough(false)
	_toggle_menu(true)
	call_deferred("_release_finished_streams")

func _release_finished_streams() -> void:
	preview_player.stop()
	video_player.stop()
	alpha_player.stop()
	tts_audio_player.stop()
	video_player.stream = null
	alpha_player.stream = null
	active_texture = null
	active_alpha_texture = null
	subtitles = null
	subtitle_path = ""
	shader_material.set_shader_parameter("video_tex", PlaceholderTexture2D.new())
	shader_material.set_shader_parameter("alpha_tex", PlaceholderTexture2D.new())

func _update_menu() -> void:
	if not is_node_ready():
		return
	if using_web_library:
		path_label.text = web_parts_title if not web_parts_title.is_empty() else web_library_url
	elif not current_directory.is_empty():
		path_label.text = _shorten_left(current_directory.replace("\\", "/"), 80)
	if search_active:
		_update_keyboard_selection()
		search_label.text = "SEARCH: %s   |   Stick: move key  |  Trigger: press  |  Grip: delete  |  Left A: finish" % search_query
		search_label.add_theme_color_override("font_color", Color(1.0, 0.82, 0.35))
	elif not search_query.is_empty():
		search_label.text = "SEARCH: %s  |  %d results  |  F or left A/X to edit" % [
			search_query,
			browser_entries.size(),
		]
		search_label.add_theme_color_override("font_color", Color(0.78, 0.9, 1.0))
	else:
		search_label.text = "Press F or left A/X in the menu to search filenames"
		search_label.add_theme_color_override("font_color", Color(0.55, 0.72, 0.88))

	@warning_ignore("integer_division")
	var first_visible := (selected_index / MENU_ROWS) * MENU_ROWS
	for card_index in MENU_ROWS:
		var card: Dictionary = menu_cards[card_index]
		var panel: PanelContainer = card.panel
		var image: TextureRect = card.image
		var title: Label = card.title
		var meta: Label = card.meta
		var style: StyleBoxFlat = card.style
		var entry_index := first_visible + card_index
		card.entry_index = entry_index
		if entry_index >= browser_entries.size():
			panel.visible = false
			continue

		panel.visible = true
		var entry: Dictionary = browser_entries[entry_index]
		var selected := entry_index == selected_index
		style.border_color = Color(0.98, 0.72, 0.25) if selected else Color(0.16, 0.23, 0.32)
		style.bg_color = Color(0.075, 0.10, 0.15) if selected else Color(0.045, 0.06, 0.09)
		title.text = str(entry.name)
		meta.text = _browser_entry_meta(entry)
		image.texture = placeholder_texture
		_load_card_thumbnail(card_index, entry)

	_request_selected_preview(selected_index)
	_update_status()

func _browser_entry_meta(entry: Dictionary) -> String:
	if bool(entry.get("is_web_back", false)):
		return "RETURN TO LIBRARY"
	if bool(entry.get("is_dir", false)):
		return "FOLDER"
	if bool(entry.get("is_remote_media", false)):
		return "VIDEO PART"
	if bool(entry.get("is_remote", false)):
		var seconds := float(entry.get("duration", 0.0))
		return "%s  |  VR VIDEO" % _format_time(seconds) if seconds > 0.0 else "VR VIDEO"
	return "VIDEO  |  " + str(entry.path).get_extension().to_upper()

func _load_card_thumbnail(card_index: int, entry: Dictionary) -> void:
	var image: TextureRect = menu_cards[card_index].image
	var thumbnail_url := str(entry.get("thumbnail", ""))
	if thumbnail_url.is_empty() and not bool(entry.get("is_remote", false)):
		var thumbnail := _find_local_thumbnail(str(entry.get("path", "")))
		if thumbnail != null:
			image.texture = thumbnail
		return
	if thumbnail_url.is_empty():
		return
	if thumbnail_cache.has(thumbnail_url):
		image.texture = thumbnail_cache[thumbnail_url]
		return

	thumbnail_request_urls[card_index] = thumbnail_url
	var request := thumbnail_requests[card_index]
	if request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		request.cancel_request()
	request.request(thumbnail_url)

func _update_scrubber() -> void:
	if scrubber_root == null:
		return
	scrubber_root.visible = playback_paused and not menu_open and not playback_path.is_empty()
	if not scrubber_root.visible:
		return
	var length := video_player.get_stream_length()
	var position := video_player.get_stream_position()
	scrubber_progress.max_value = maxf(length, 1.0)
	scrubber_progress.value = clampf(position, 0.0, maxf(length, 1.0))
	scrubber_label.text = "%s   %s / %s   Left stick: 10s  |  Right stick: 1s" % [
		playback_path.get_file(),
		_format_time(position),
		_format_time(length),
	]

func _update_subtitles() -> void:
	if subtitle_root == null:
		return
	var data_available := subtitles != null and not menu_open and not playback_path.is_empty()
	if Time.get_ticks_msec() < phonon_notice_until and not menu_open and not playback_path.is_empty():
		subtitle_root.visible = true
		subtitle_label.text = phonon_status
		return
	subtitle_root.visible = subtitles_enabled and data_available
	if not data_available:
		return
	var text := str(subtitles.call("get_subtitle_at_time", video_player.get_stream_position()))
	subtitle_label.text = text if subtitles_enabled else ""
	subtitle_root.visible = subtitles_enabled and not text.is_empty()
	_update_subtitle_tts(text)

func _toggle_subtitles() -> void:
	subtitles_enabled = not subtitles_enabled
	_save_settings()
	_update_subtitles()
	_update_menu()

func _toggle_subtitle_tts() -> void:
	if phonon_speaker == null:
		phonon_status = "UNAVAILABLE"
		_show_error("Phonon TTS addon is unavailable.")
		return
	subtitle_tts_enabled = not subtitle_tts_enabled
	if subtitle_tts_enabled:
		subtitles_enabled = true
		_apply_tts_video_volume()
		last_spoken_subtitle = ""
		phonon_status = "LOADING" if not phonon_loaded else "READY"
		phonon_notice_until = Time.get_ticks_msec() + 8000
		if not phonon_loaded and not phonon_load_started:
			phonon_load_started = true
			phonon_speaker.call("load_model")
			print("Loading experimental subtitle voice...")
	else:
		phonon_status = "OFF"
		_stop_subtitle_tts()
		_restore_video_volume()
	_save_settings()
	_update_subtitles()
	_update_menu()

func _update_subtitle_tts(text: String) -> void:
	if not subtitle_tts_enabled or not phonon_loaded or playback_paused:
		return
	var cue := text.strip_edges()
	if cue.is_empty() or cue == last_spoken_subtitle:
		return
	last_spoken_subtitle = cue
	phonon_status = "SPEAKING"
	if phonon_speaker.call("is_speaking"):
		phonon_speaker.call("stop")
	phonon_speaker.call("speak", cue)

func _on_phonon_loaded() -> void:
	phonon_loaded = true
	phonon_load_started = false
	phonon_status = "READY"
	phonon_notice_until = 0
	last_spoken_subtitle = ""
	phonon_voices = phonon_speaker.call("voices")
	if phonon_voice not in phonon_voices:
		phonon_voice = "Honeysuckle" if "Honeysuckle" in phonon_voices else str(phonon_voices[0])
	phonon_speaker.set("voice", phonon_voice)
	phonon_status = "READY: " + phonon_voice
	print("Experimental subtitle voice ready. Voice: ", phonon_voice, ". Available: ", phonon_voices)

func _cycle_tts_voice(direction: int = 1) -> void:
	if phonon_speaker == null or not phonon_loaded or phonon_voices.is_empty():
		_show_error("Load subtitle narration with P before choosing a voice.")
		return
	_stop_current_tts_speech()
	var current_index := phonon_voices.find(phonon_voice)
	var next_index := posmod(current_index + direction, phonon_voices.size())
	phonon_voice = phonon_voices[next_index]
	phonon_speaker.set("voice", phonon_voice)
	phonon_status = "READY: " + phonon_voice
	phonon_notice_until = Time.get_ticks_msec() + 4000
	_save_settings()
	_update_menu()

func _on_phonon_load_failed(message: String) -> void:
	phonon_loaded = false
	phonon_load_started = false
	subtitle_tts_enabled = false
	phonon_status = "LOAD FAILED: " + _shorten_middle(message, 72)
	phonon_notice_until = Time.get_ticks_msec() + 10000
	_restore_video_volume()
	push_error("Subtitle TTS failed to load: %s" % message)
	_update_menu()

func _on_phonon_started() -> void:
	_apply_tts_video_volume()

func _on_phonon_finished() -> void:
	_apply_tts_video_volume()
	phonon_status = "READY" if subtitle_tts_enabled else "OFF"

func _on_phonon_error(message: String) -> void:
	_apply_tts_video_volume()
	phonon_status = "ERROR"
	push_warning("Subtitle TTS error: " + message)

func _apply_tts_video_volume() -> void:
	video_player.volume_db = TTS_MUTE_VOLUME_DB if subtitle_tts_enabled else volume_db

func _restore_video_volume() -> void:
	video_player.volume_db = volume_db if not subtitle_tts_enabled else TTS_MUTE_VOLUME_DB

func _stop_subtitle_tts() -> void:
	_stop_current_tts_speech()
	_restore_video_volume()
	last_spoken_subtitle = ""
	phonon_status = "READY" if subtitle_tts_enabled and phonon_loaded else "OFF" if not subtitle_tts_enabled else phonon_status

func _stop_current_tts_speech() -> void:
	if phonon_speaker != null and phonon_speaker.call("is_speaking"):
		phonon_speaker.call("stop")
	_apply_tts_video_volume()

func _update_status() -> void:
	if status_label == null:
		return
	var position := ""
	if not playback_path.is_empty():
		position = "  |  %s / %s" % [
			_format_time(video_player.get_stream_position()),
			_format_time(video_player.get_stream_length()),
		]
	status_label.text = (
		"Library: %s  |  Decoder: %s  |  Stereo: %s%s  |  Matte: %s  |  Passthrough: %s  |  Subs: %s  |  TTS: %s  |  Zoom: %.2fx  |  Height: %+.3f  |  Vol: %.0fdB%s\n"
		+ "Alignment: shared X %+.3f  |  L %+.3f,%+.3f  |  R %+.3f,%+.3f\n"
		+ "Left A search/menu  |  Right A menu  |  Trigger select  |  Thumbstick browse/seek/volume  |  R recenter\n"
		+ "Keyboard: F search, Enter, Space, A matte, U subtitles, P voice, S eye swap, C/V align, T reset"
	) % [
		"WAMP" if using_web_library else "Local",
		DECODER_NAME,
		STEREO_NAMES[stereo_mode],
		" [SWAPPED]" if swap_stereo_eyes else "",
		ALPHA_NAMES[alpha_mode],
		"ON" if passthrough_active else "OFF",
		"ON" if subtitles_enabled and subtitles != null else "OFF",
		phonon_status,
		view_zoom,
		screen_height_offset,
		volume_db,
		position,
		convergence_offset,
		left_eye_offset.x,
		left_eye_offset.y,
		right_eye_offset.x,
		right_eye_offset.y,
	]

func _handle_user_arguments() -> void:
	var arguments := OS.get_cmdline_user_args()
	for index in arguments.size():
		if arguments[index] == "--web-item" and index + 1 < arguments.size():
			requested_web_item = arguments[index + 1].to_int()
		elif arguments[index].begins_with("--web-item="):
			requested_web_item = arguments[index].trim_prefix("--web-item=").to_int()
		if arguments[index] == "--web-part" and index + 1 < arguments.size():
			requested_web_part = arguments[index + 1].to_int()
		elif arguments[index].begins_with("--web-part="):
			requested_web_part = arguments[index].trim_prefix("--web-part=").to_int()
	_request_queued_web_item()

	for index in arguments.size():
		if arguments[index] == "--library" and index + 1 < arguments.size():
			_use_argument_directory(arguments[index + 1])
		elif arguments[index].begins_with("--library="):
			_use_argument_directory(arguments[index].trim_prefix("--library="))
		elif arguments[index] == "--video" and index + 1 < arguments.size():
			load_video(arguments[index + 1])
		elif arguments[index].begins_with("--video="):
			load_video(arguments[index].trim_prefix("--video="))

func _use_argument_directory(path: String) -> void:
	prefer_web_library = false
	if catalog_request != null:
		catalog_request.cancel_request()
	using_web_library = false
	path = path.replace("\\", "/").rstrip("/")
	if not DirAccess.dir_exists_absolute(path):
		_show_error("Command-line library path does not exist: %s" % path)
		return
	current_directory = path
	_refresh_browser()
	_save_settings()
	_update_menu()

func _format_time(seconds: float) -> String:
	if seconds <= 0.0:
		return "--:--"
	var whole_seconds := int(seconds)
	@warning_ignore("integer_division")
	return "%02d:%02d" % [whole_seconds / 60, whole_seconds % 60]

func _shorten_left(text: String, maximum: int) -> String:
	if text.length() <= maximum:
		return text
	return "..." + text.right(maximum - 3)

func _shorten_middle(text: String, maximum: int) -> String:
	if text.length() <= maximum:
		return text
	var keep := (maximum - 3) / 2
	return text.left(keep) + "..." + text.right(keep)

func _show_error(message: String) -> void:
	push_error(message)
	if status_label != null:
		status_label.text = "ERROR: " + message
		menu_root.visible = true

func _show_startup_warning(message: String) -> void:
	push_warning(message)
	print("VR Player: ", message)

func _exit_tree() -> void:
	_stop_subtitle_tts()
	_set_passthrough(false)
	if openxr_interface != null and openxr_interface.is_initialized():
		openxr_interface.uninitialize()
	_save_settings()
