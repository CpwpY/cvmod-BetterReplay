extends Node
## BetterReplay — 回放增强（0.70+）
## 通过 ModLoader 的 aux_script 接口加载。
## 功能：
##   1. 自动开启录制
##   2. 回放列表：锁定 / 收藏 / 导出 / 设置
##   3. 可设置回放保存上限，超过上限自动删除最老的未锁定回放
##   4. 回放播放倍速 0.1x ~ 5.0x
##   5. 回放中显示技术统计（记分牌 + 每名球员的扣球/拦网/发球/进攻）

const TAG := "[BetterReplay]"
const CONFIG_PATH := "user://BetterReplay.json"
const RECORDER_PATCH_NAME := "RecorderPatch.gd"
const SKILL_MONITOR_NAME := "SkillMonitor.gd"
const REPLAY_DIR := "user://replays"
const EXPORT_SUBDIR := "CyberVolleyReplays"
const EXPORT_DIR_ENV := "CV_REPLAY_EXPORT_DIR"
const SPEEDS := [0.1, 0.3, 0.5, 0.8, 1.0, 1.5, 2.0, 3.0, 5.0]
const SPEED_LABELS := ["0.1x", "0.3x", "0.5x", "0.8x", "1.0x", "1.5x", "2.0x", "3.0x", "5.0x"]
const DEFAULT_MAX_REPLAYS := 20
const MAX_LIMIT := 999
const COPY_CHUNK := 131072
const FRAME_EPS := 0.0005
const AUTO_DELETE_CONFIG_KEY := "auto_delete_after_export"
## 录制端在“一局结束等待下一局/暂停”期间会停止发包：ReplayPlayer 的帧号是
## Engine.get_physics_frames()，于是回放里出现几秒到几十秒的空帧段。
## 回放按帧号逐帧推进，遇到这种空隙就会原地等这么久（同时游戏 timeScale=0，
## 表现就是球停在空中、比分不动）；这里在回放开始时把超长空隙压短。
const GAP_TRIM_THRESHOLD := 90
const GAP_TRIM_MAX := 24
## 0.72.10 Player._show_perfect_outline 的 Tween 正常 0.5s 清除；这里只做回放侧兜底。
const REPLAY_OUTLINE_FALLBACK_SEC := 0.7
## 0.73 Glow：官方 _show_perfect_outline 用 defend.modulate=2.6 保持0.5s再0.25s淡回白，
## 不再置 perfect_outline=true。兜底必须晚于0.75s总时长（留一帧余量），不能沿用0.7s提前清。
const REPLAY_GLOW_FALLBACK_SEC := 0.85
const FAV_FILTER_EMPTY := "★ 还没有收藏的回放"
const RECORDER_STATE_KEYS := [
	"dir_path", "enabled", "is_recording", "recorded_count",
	"_local_mode", "_snapshot_pending", "_packets", "_meta",
]

var _booted := false
var _mod_root := ""
var _max_replays := DEFAULT_MAX_REPLAYS
var _speed := 1.0
var _auto_delete_after_export := false
var _items: Dictionary = {}
var _stats_visible := true

var _recorder_swapped := false
var _skill_monitor: Node = null
var _replay_saved_connected := false
var _auto_record_next_ms := 0
var _playback_accum := 0.0
var _signals_connected := false

var _list_panel: Control
var _btn_lock: Button
var _btn_fav: Button
var _btn_import: Button
var _btn_fav_filter: Button
var _btn_export: Button
var _btn_settings: Button
var _list_poll_next_ms := 0
var _selected_path := ""
var _favorites_only := false
var _import_dialog: FileDialog

var _replay_bar: Control
var _speed_option: OptionButton
var _stats_btn: Button

var _settings_layer: CanvasLayer
var _settings_spin: SpinBox
var _settings_auto_delete: CheckButton
var _delete_all_dialog: ConfirmationDialog

var _stats_layer: CanvasLayer
var _stats_root: Control
var _stats_panel: PanelContainer
var _stats_score_label: Label
var _stats_grid: GridContainer
var _stats_signature := ""
var _stats_rows: Array = []
var _stats_path := ""
var _attack_events: Array = []
var _stats_poll_next_ms := 0
var _name_timeline: Dictionary = {}
var _last_replay_played := -1
var _last_replay_dragging := false
var _replay_outline_watch: Dictionary = {}
## 0.5.2：回放开始前保存当前对局设置，回放结束后还原；录制时的设置记在 meta.match_settings。
var _pre_replay_match_settings: Dictionary = {}
## 0.73.2 新增的每名球员后排跳区标记（backRowJumpZone）时间线，用于 seek 后恢复。
var _back_row_zone_timeline: Dictionary = {}


# ============================ 生命周期 ============================

func apply(mod_root: String) -> void:
	_booted = true
	_mod_root = mod_root
	_load_config()
	set_process(true)
	set_physics_process(true)
	_connect_player_signals()
	_ensure_recorder_patch()
	_ensure_skill_monitor()
	_ensure_auto_record()


func reset() -> void:
	_booted = false
	set_process(false)
	set_physics_process(false)
	_disconnect_player_signals()
	_restore_replay_player()
	_close_settings()
	_close_import_dialog()
	_remove_list_controls()
	_remove_bar_controls()
	_destroy_stats_ui()
	_free_skill_monitor()
	_restore_recorder()
	_favorites_only = false
	_restore_pre_replay_match_settings()
	_back_row_zone_timeline.clear()


func uninstall(_mod_root: String) -> void:
	if FileAccess.file_exists(CONFIG_PATH):
		DirAccess.remove_absolute(CONFIG_PATH)


func _process(delta: float) -> void:
	if not _booted:
		return
	_guard_replay_runtime()
	_monitor_replay_runtime_fx(delta)
	_ensure_recorder_patch()
	_ensure_skill_monitor()
	_ensure_auto_record_periodic()
	_ensure_list_ui()
	_ensure_replay_bar_ui()
	_ensure_stats_ui()
	_update_stats_visibility()

	var now := Time.get_ticks_msec()
	if now >= _list_poll_next_ms:
		_list_poll_next_ms = now + 120
		_update_list_ui()
	if now >= _stats_poll_next_ms:
		_stats_poll_next_ms = now + 150
		_refresh_stats_ui()


## 0.70.3/0.70.4 房间收尾/回到标题会留下 time_scale=0 / is_stop=true；
## 回放开始后若它们又被置上，ReplayPlayer 会整段不推进（球停在上空、比分不动）。
## 只修非暂停状态下的非正时间尺度残留。原生回放栏暂停就是 Game.is_stop=true
## + time_scale=0；0.2.9 在这里每帧清掉它，导致 0.72.10 回放暂停按钮无效。
## 开播时的一次性清残留仍由 _force_unstick_replay() 负责；暂停期间不再接管。
func _guard_replay_runtime() -> void:
	if not is_instance_valid(ReplayPlayer) or not ReplayPlayer.is_playing:
		return
	if bool(Game.get("is_stop")):
		# 0.72.10 完美拦网的描边 Tween 会被 time_scale=0 冻结；暂停时主动收掉残留。
		_clear_replay_perfect_outlines()
		return
	if float(Game.get("time_scale")) <= 0.0001:
		Game.time_scale = 1.0
	if float(Game.get("command_time_scale")) <= 0.0001:
		Game.command_time_scale = 1.0
	# 极端情况：Game.time_scale 已是 1，但 Engine.time_scale 仍停在 0（残留暂停/切场景）
	if Engine.time_scale <= 0.0001:
		Engine.time_scale = 1.0
	if absf(_speed - 1.0) < 0.0001:
		if not ReplayPlayer.is_physics_processing():
			ReplayPlayer.set_physics_process(true)


## 0.72.10 的完美拦网成功描边：Player._show_perfect_outline() 置 defend.perfect_outline=true，
## 由 0.5s Tween 回调清除；ReplayPlayer.stop()/seek()/暂停/倍速切换都不清它。
## 回放侧在生命周期节点主动清掉；旧版本没有该方法时自动跳过。
func _clear_replay_perfect_outlines() -> void:
	_replay_outline_watch.clear()
	if not is_instance_valid(Game):
		return
	for player in Game.players:
		if player != null and is_instance_valid(player) and player.has_method("_clear_perfect_outline"):
			player.call("_clear_perfect_outline")


## 回放中用户拖动/点击进度条：ReplayBar 平时用 set_value_no_signal 更新进度，
## 能触发 value_changed 的只有用户 seek。
func _on_replay_progress_scrubbed(_value: float) -> void:
	if _booted and is_instance_valid(ReplayPlayer) and ReplayPlayer.is_playing:
		_clear_replay_perfect_outlines()
		_replay_outline_watch.clear()


## 回放运行期特效兜底：
## 1) 拖动 seek 或进度回跳/大跳后清掉上一位置的完美拦网描边；
## 2) 正常情况下游戏 Tween 0.5s 自己清除；若计时器被冻结/丢失，0.7s 后回收，
##    新一次成功会创建新 Tween，计时随之重置，不会把正常新特效提前清掉。
func _monitor_replay_runtime_fx(delta: float) -> void:
	if not is_instance_valid(ReplayPlayer) or not ReplayPlayer.is_playing:
		_last_replay_played = -1
		_last_replay_dragging = false
		_replay_outline_watch.clear()
		return
	if bool(Game.get("is_stop")):
		return
	var played := int(ReplayPlayer.get("played_count"))
	var dragging := bool(ReplayPlayer.get("_is_dragging"))
	var seeked := dragging or _last_replay_dragging
	if _last_replay_played >= 0 and (played < _last_replay_played or played - _last_replay_played > 90):
		seeked = true
	_last_replay_played = played
	_last_replay_dragging = dragging
	if seeked:
		_clear_replay_perfect_outlines()
		return
	var next_watch: Dictionary = {}
	for player in Game.players:
		if player == null or not is_instance_valid(player) or not player.has_method("_clear_perfect_outline"):
			continue
		var defend_node = player.get("defend")
		if defend_node == null or not is_instance_valid(defend_node):
			continue
		var has_outline := bool(defend_node.get("perfect_outline"))
		var glow_active := false
		if defend_node is CanvasItem:
			glow_active = (defend_node as CanvasItem).modulate != Color.WHITE
		# 0.72.10 旧描边看 flag；0.73 默认 Glow 看 defend.modulate（官方清理会复位白）。
		if not has_outline and not glow_active:
			continue
		var fallback_sec := REPLAY_GLOW_FALLBACK_SEC if glow_active and not has_outline else REPLAY_OUTLINE_FALLBACK_SEC
		var key := player.get_instance_id()
		var tween = player.get("_perfect_outline_tween")
		var token: int = 0
		if tween != null and is_instance_valid(tween):
			token = int(tween.get_instance_id())
		var elapsed: float = delta
		if _replay_outline_watch.has(key):
			var rec: Dictionary = _replay_outline_watch[key]
			if int(rec.get("tween", -1)) == token:
				elapsed = float(rec.get("elapsed", 0.0)) + delta
		if elapsed >= fallback_sec:
			player.call("_clear_perfect_outline")
			continue
		next_watch[key] = {"tween": token, "elapsed": elapsed, "glow": glow_active}
	_replay_outline_watch = next_watch


func _physics_process(_delta: float) -> void:
	if not _booted:
		return
	_drive_replay_player()


# ============================ 配置读写 ============================

func _load_config() -> void:
	_max_replays = DEFAULT_MAX_REPLAYS
	_speed = 1.0
	_auto_delete_after_export = false
	_items = {}
	if not FileAccess.file_exists(CONFIG_PATH):
		return
	var file := FileAccess.open(CONFIG_PATH, FileAccess.READ)
	if file == null:
		return
	var parsed = JSON.parse_string(file.get_as_text())
	file.close()
	if not (parsed is Dictionary):
		return
	_max_replays = clampi(int(parsed.get("max_replays", DEFAULT_MAX_REPLAYS)), 1, MAX_LIMIT)
	_speed = _normalize_speed(float(parsed.get("speed", 1.0)))
	_auto_delete_after_export = bool(parsed.get(AUTO_DELETE_CONFIG_KEY, false))
	var items = parsed.get("items", {})
	var dirty := false
	if items is Dictionary:
		for key in items:
			var item = items[key]
			if item is Dictionary:
				var was_favorite := bool(item.get("favorite", false))
				var was_locked := bool(item.get("locked", false))
				if was_favorite and not was_locked:
					# 旧版本收藏不自动锁定；加载时迁移为已锁定。
					was_locked = true
					dirty = true
				_items[str(key)] = {
					"locked": was_locked,
					"favorite": was_favorite,
				}
	if dirty:
		_save_config()


func _save_config() -> void:
	var data := {
		"max_replays": _max_replays,
		"speed": _speed,
		"auto_delete_after_export": _auto_delete_after_export,
		"items": _items,
	}
	var file := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(data, "\t"))
	file.close()


func _normalize_speed(value: float) -> float:
	for s in SPEEDS:
		if absf(float(s) - value) < 0.0001:
			return float(s)
	return 1.0


func _speed_index() -> int:
	for i in range(SPEEDS.size()):
		if absf(float(SPEEDS[i]) - _speed) < 0.0001:
			return i
	return 4


func _get_item(path: String) -> Dictionary:
	var key := path.get_file()
	var item = _items.get(key, {})
	if item is Dictionary:
		return {
			"locked": bool(item.get("locked", false)),
			"favorite": bool(item.get("favorite", false)),
		}
	return {"locked": false, "favorite": false}


func _set_item(path: String, field: String, value: bool) -> void:
	var key := path.get_file()
	if key.is_empty():
		return
	var item := _get_item(path)
	item[field] = value
	_items[key] = item
	_save_config()


func _replay_dir() -> String:
	var rec = get_node_or_null("/root/ReplayRecorder")
	if rec != null:
		var dir := str(rec.get("dir_path"))
		if not dir.is_empty():
			return dir
	return REPLAY_DIR


# ============================ 录制器接管 / 自动录制 ============================

func _snapshot_recorder(rec) -> Dictionary:
	var state := {}
	for key in RECORDER_STATE_KEYS:
		state[key] = rec.get(key)
	return state


func _restore_recorder_state(rec, state: Dictionary) -> void:
	for key in state:
		rec.set(key, state[key])


func _ensure_recorder_patch() -> void:
	if _recorder_swapped:
		return
	var rec = get_node_or_null("/root/ReplayRecorder")
	if rec == null:
		return
	var patch_script = load(_mod_root.path_join(RECORDER_PATCH_NAME))
	if patch_script == null:
		push_warning(TAG + " 找不到 RecorderPatch.gd")
		return
	var state := _snapshot_recorder(rec)
	rec.set_script(patch_script)
	_restore_recorder_state(rec, state)
	if rec.has_method("_ensure_connected"):
		rec.call("_ensure_connected")
	_recorder_swapped = true
	print(TAG, " 已接管回放清理逻辑")


func _restore_recorder() -> void:
	if not _recorder_swapped:
		return
	var rec = get_node_or_null("/root/ReplayRecorder")
	if rec == null:
		return
	var original = load("res://Game/ReplayRecorder.gd")
	if original == null:
		return
	var state := _snapshot_recorder(rec)
	rec.set_script(original)
	_restore_recorder_state(rec, state)
	if rec.has_method("_ensure_connected"):
		rec.call("_ensure_connected")
	_recorder_swapped = false


func _ensure_skill_monitor() -> void:
	_connect_recorder_signals()
	if is_instance_valid(_skill_monitor):
		return
	var script = load(_mod_root.path_join(SKILL_MONITOR_NAME))
	if script == null:
		return
	_skill_monitor = Node.new()
	_skill_monitor.name = "BRSkillMonitor"
	_skill_monitor.set_script(script)
	add_child(_skill_monitor)


func _free_skill_monitor() -> void:
	if is_instance_valid(_skill_monitor):
		_skill_monitor.queue_free()
	_skill_monitor = null
	if _replay_saved_connected:
		var rec = get_node_or_null("/root/ReplayRecorder")
		if rec != null and rec.has_signal("replay_saved") and rec.replay_saved.is_connected(_on_replay_saved):
			rec.replay_saved.disconnect(_on_replay_saved)
		_replay_saved_connected = false


func _connect_recorder_signals() -> void:
	if _replay_saved_connected:
		return
	var rec = get_node_or_null("/root/ReplayRecorder")
	if rec == null or not rec.has_signal("replay_saved"):
		return
	if not rec.replay_saved.is_connected(_on_replay_saved):
		rec.replay_saved.connect(_on_replay_saved)
	_replay_saved_connected = true


func _on_replay_saved(path: String) -> void:
	if is_instance_valid(_skill_monitor) and _skill_monitor.has_method("finalize"):
		_skill_monitor.call("finalize", path)


func _free_replay_player_buffers() -> void:
	if not is_instance_valid(ReplayPlayer):
		return
	if bool(ReplayPlayer.get("is_playing")):
		return
	# 原版播放结束后仍保留整份 _packets；大回放再播下一条时会双份占内存导致卡退。
	ReplayPlayer.set("_packets", [])
	ReplayPlayer.set("_meta", {})
	ReplayPlayer.set("_tracks", {})
	ReplayPlayer.set("_checkpoints", {})
	_attack_events.clear()
	_stats_path = ""


func _ensure_auto_record() -> void:
	var rec = get_node_or_null("/root/ReplayRecorder")
	if rec == null:
		return
	if not bool(rec.get("enabled")):
		if rec.has_method("set_enabled"):
			rec.call("set_enabled", true)
		else:
			rec.set("enabled", true)


func _ensure_auto_record_periodic() -> void:
	var now := Time.get_ticks_msec()
	if now < _auto_record_next_ms:
		return
	_auto_record_next_ms = now + 1000
	_ensure_auto_record()


# ============================ ReplayPlayer 信号与倍速驱动 ============================

func _connect_player_signals() -> void:
	if _signals_connected or not is_instance_valid(ReplayPlayer):
		return
	if ReplayPlayer.has_signal("replay_started") and not ReplayPlayer.replay_started.is_connected(_on_replay_started):
		ReplayPlayer.replay_started.connect(_on_replay_started)
	if ReplayPlayer.has_signal("replay_finished") and not ReplayPlayer.replay_finished.is_connected(_on_replay_finished):
		ReplayPlayer.replay_finished.connect(_on_replay_finished)
	if ReplayPlayer.has_signal("progress_changed") and not ReplayPlayer.progress_changed.is_connected(_on_replay_progress):
		ReplayPlayer.progress_changed.connect(_on_replay_progress)
	_signals_connected = true


func _disconnect_player_signals() -> void:
	if not is_instance_valid(ReplayPlayer):
		_signals_connected = false
		return
	if ReplayPlayer.has_signal("replay_started") and ReplayPlayer.replay_started.is_connected(_on_replay_started):
		ReplayPlayer.replay_started.disconnect(_on_replay_started)
	if ReplayPlayer.has_signal("replay_finished") and ReplayPlayer.replay_finished.is_connected(_on_replay_finished):
		ReplayPlayer.replay_finished.disconnect(_on_replay_finished)
	if ReplayPlayer.has_signal("progress_changed") and ReplayPlayer.progress_changed.is_connected(_on_replay_progress):
		ReplayPlayer.progress_changed.disconnect(_on_replay_progress)
	_signals_connected = false


func _on_replay_started(_path: String) -> void:
	_playback_accum = 0.0
	_compress_replay_gaps()
	_build_name_timeline()
	_apply_recorded_match_settings()
	_build_back_row_jump_zone_timeline()
	_sync_back_row_jump_zones(0)
	_force_unstick_replay()
	_clear_replay_perfect_outlines()
	_last_replay_played = int(ReplayPlayer.get("played_count")) if is_instance_valid(ReplayPlayer) else -1
	_last_replay_dragging = false
	_stats_path = ""
	_attack_events.clear()
	_stats_signature = ""
	_stats_rows.clear()
	_refresh_stats_ui()


func _force_unstick_replay() -> void:
	# 主机端录的回放可能从开局 loading 的 timeScale=0 包开始；旧版 0.2.3 没守卫，
	# 一进场就被冻住、整局球悬空/比分不动。回放一开始就先把残留暂停清掉。
	if bool(Game.get("is_stop")):
		Game.is_stop = false
	if float(Game.get("time_scale")) <= 0.0001:
		Game.time_scale = 1.0
	if float(Game.get("command_time_scale")) <= 0.0001:
		Game.command_time_scale = 1.0
	if Engine.time_scale <= 0.0001:
		Engine.time_scale = 1.0
	if is_instance_valid(ReplayPlayer) and absf(_speed - 1.0) < 0.0001 and not ReplayPlayer.is_physics_processing():
		ReplayPlayer.set_physics_process(true)


func _compress_replay_gaps() -> int:
	if not is_instance_valid(ReplayPlayer):
		return 0
	var packets = ReplayPlayer.get("_packets")
	if not (packets is Array) or packets.size() < 2:
		return 0
	var shift := 0
	var trimmed := 0
	var last_f := int((packets[0] as Dictionary).get("f", 0))
	for i in range(1, packets.size()):
		var pk = packets[i]
		if not (pk is Dictionary):
			continue
		var orig_f := int((pk as Dictionary).get("f", 0))
		var new_f := orig_f - shift
		var gap := new_f - last_f
		if gap > GAP_TRIM_THRESHOLD:
			var cut := gap - GAP_TRIM_MAX
			shift += cut
			new_f -= cut
			trimmed += 1
		(pk as Dictionary)["f"] = new_f
		last_f = new_f
	if trimmed > 0:
		print(TAG, " 压缩回放长停顿 ", trimmed, " 处（帧空隙 > ", GAP_TRIM_THRESHOLD, " → ", GAP_TRIM_MAX, "）")
	return trimmed


func _on_replay_finished(_path: String) -> void:
	_playback_accum = 0.0
	_name_timeline.clear()
	_back_row_zone_timeline.clear()
	_restore_pre_replay_match_settings()
	_clear_replay_perfect_outlines()
	_last_replay_played = -1
	_last_replay_dragging = false
	_refresh_stats_ui()
	call_deferred("_free_replay_player_buffers")


func _on_replay_progress(played: int, _total: int) -> void:
	_sync_back_row_jump_zones(played)


## 0.5.2：录制时 meta 带了 match_settings（RecorderPatch._build_meta/save 写入）。
## 0.73.2 新增 no_parry_zone_percent；不恢复它（以及其他场地/发球线设置）的话，
## 回放会用当前大厅的设置，禁区内是否能弹反、后排界线都会和录制时不一致。
## 旧回放没有该 meta 字段时保持原行为；有但缺少 no_parry 的旧版本回放先 reset
## 再 replace，保证 0.73.2 上旧回放 no_parry 回到默认 0（不误套当前大厅禁区）。
func _apply_recorded_match_settings() -> void:
	if not is_instance_valid(Game) or not is_instance_valid(ReplayPlayer):
		return
	var ms = Game.get("match_settings")
	if ms == null or not ms.has_method("to_dict") or not ms.has_method("replace"):
		return
	var meta = ReplayPlayer.get("_meta")
	if not (meta is Dictionary):
		return
	var recorded = (meta as Dictionary).get("match_settings", null)
	if (recorded is Dictionary) and not (recorded as Dictionary).is_empty():
		var supported_recorded := _filter_supported_match_settings(ms, recorded as Dictionary)
		if supported_recorded.is_empty():
			return
		if _pre_replay_match_settings.is_empty():
			var current = ms.call("to_dict")
			if current is Dictionary:
				_pre_replay_match_settings = (current as Dictionary).duplicate(true)
		if ms.has_method("reset"):
			ms.call("reset")
		ms.call("replace", supported_recorded)
		_apply_match_settings_to_map_keep_replay_target()
		if Game.has_signal("match_settings_changed"):
			Game.emit_signal("match_settings_changed", ms.call("to_dict"))
		print(TAG, " 回放应用录制时对局设置：", ms.call("to_dict"))
		return
	# 旧回放 / 未带 match_settings 的回放：0.73.2 新字段 no_parry_zone_percent
	# 在录制时并不存在，按默认 0 播放；其他设置（旧版同样没存）保持当前值。
	if not ms.has_method("reset"):
		return
	var current_now = ms.call("to_dict")
	if not (current_now is Dictionary):
		return
	var filtered_current := _filter_supported_match_settings(ms, current_now as Dictionary)
	if not filtered_current.has("no_parry_zone_percent"):
		return
	if int(filtered_current["no_parry_zone_percent"]) == 0:
		return
	if _pre_replay_match_settings.is_empty():
		_pre_replay_match_settings = (current_now as Dictionary).duplicate(true)
	var patched := (current_now as Dictionary).duplicate(true)
	patched["no_parry_zone_percent"] = 0
	ms.call("replace", patched)
	_apply_match_settings_to_map_keep_replay_target()
	if Game.has_signal("match_settings_changed"):
		Game.emit_signal("match_settings_changed", ms.call("to_dict"))


func _restore_pre_replay_match_settings() -> void:
	if _pre_replay_match_settings.is_empty():
		return
	var saved := _pre_replay_match_settings
	_pre_replay_match_settings = {}
	if not is_instance_valid(Game):
		return
	var ms = Game.get("match_settings")
	if ms == null or not ms.has_method("to_dict") or not ms.has_method("replace"):
		return
	if ms.has_method("reset"):
		ms.call("reset")
	ms.call("replace", _filter_supported_match_settings(ms, saved))
	_apply_match_settings_to_map_keep_replay_target()
	if Game.has_signal("match_settings_changed"):
		Game.emit_signal("match_settings_changed", ms.call("to_dict"))


## 跨版本回放保护：只把当前游戏 MatchSettingsData.DEFAULTS 认识的键交给
## replace()，否则旧版 replace() 遇到未知键（例如 0.73.2 的 no_parry_zone_percent
## 在 0.73.1 上）会整包拒绝，反而把所有设置丢掉。
func _filter_supported_match_settings(ms, values: Dictionary) -> Dictionary:
	if ms == null or not (values is Dictionary) or values.is_empty():
		return {}
	var defaults = null
	var scr = ms.get_script()
	if scr != null and scr.has_method("get_script_constant_map"):
		var consts = scr.call("get_script_constant_map")
		if consts is Dictionary and consts.has("DEFAULTS"):
			defaults = consts["DEFAULTS"]
	if not (defaults is Dictionary) or (defaults as Dictionary).is_empty():
		return (values as Dictionary).duplicate(true)
	var out: Dictionary = {}
	for key in values:
		if (defaults as Dictionary).has(key):
			out[key] = values[key]
	return out


## ReplayPlayer._freeze_field() 会把 singal_target_score / total_target_score 设成
## 99999 防止回放触发下一局；这里应用场地/球网/界线等设置后要把这两个值放回去。
func _apply_match_settings_to_map_keep_replay_target() -> void:
	if not is_instance_valid(Game) or not Game.has_method("apply_match_settings_to_map"):
		return
	var map = Game.get("map")
	if map == null or not is_instance_valid(map):
		return
	var keep_targets := false
	var saved_single := 0
	var saved_total := 0
	if is_instance_valid(ReplayPlayer) and (ReplayPlayer.is_playing or ReplayPlayer.ended):
		keep_targets = true
		if map.get("singal_target_score") != null:
			saved_single = int(map.get("singal_target_score"))
		if map.get("total_target_score") != null:
			saved_total = int(map.get("total_target_score"))
	Game.call("apply_match_settings_to_map")
	if keep_targets:
		map.set("singal_target_score", saved_single)
		map.set("total_target_score", saved_total)


## 0.73.2 的 ReplayPlayer._merge_into() 状态白名单还没有 backRowJumpZone：
## 直接 seek 时合并状态会缺这个字段，球员会保留 seek 之前的旧值。这里按包建立
## 每槽位的变化时间线，在播放/拖动进度后同步回真实值；旧回放没有该字段时保持 -1。
func _build_back_row_jump_zone_timeline() -> void:
	_back_row_zone_timeline.clear()
	if not is_instance_valid(ReplayPlayer):
		return
	var packets = ReplayPlayer.get("_packets")
	if not (packets is Array):
		return
	for i in range((packets as Array).size()):
		var pk = (packets as Array)[i]
		if not (pk is Dictionary):
			continue
		var d = (pk as Dictionary).get("d", {})
		if not (d is Dictionary):
			continue
		var data = (d as Dictionary).get("data", {})
		if not (data is Dictionary):
			continue
		var team_data = (data as Dictionary).get("team", {})
		if not (team_data is Dictionary):
			continue
		for team_key in team_data:
			var members = team_data[team_key]
			if not (members is Dictionary):
				continue
			for player_key in members:
				var info = members[player_key]
				if not (info is Dictionary) or not (info as Dictionary).has("backRowJumpZone"):
					continue
				var key := "%d:%d" % [int(team_key), int(player_key)]
				var val: int = clampi(int((info as Dictionary)["backRowJumpZone"]), -1, 1)
				var entries = _back_row_zone_timeline.get(key, null)
				if entries == null:
					entries = []
					_back_row_zone_timeline[key] = entries
				if (entries as Array).is_empty() or int((entries as Array)[(entries as Array).size() - 1][1]) != val:
					(entries as Array).append([i, val])


func _back_row_zone_value_at(key: String, cursor: int) -> int:
	var entries = _back_row_zone_timeline.get(key, null)
	if not (entries is Array) or (entries as Array).is_empty():
		return -1
	var arr: Array = entries
	var lo := 0
	var hi := arr.size() - 1
	var best := -1
	while lo <= hi:
		var mid := (lo + hi) >> 1
		var entry = arr[mid]
		if int(entry[0]) < cursor:
			best = mid
			lo = mid + 1
		else:
			hi = mid - 1
	if best < 0:
		return -1
	return int(arr[best][1])


func _sync_back_row_jump_zones(cursor: int) -> void:
	if _back_row_zone_timeline.is_empty() or not is_instance_valid(Game):
		return
	var teams = Game.get("teams")
	if not (teams is Dictionary):
		return
	for team_id in teams:
		var team = teams[team_id]
		if team == null or not is_instance_valid(team):
			continue
		var players = team.get("players")
		if not (players is Array):
			continue
		for p in players:
			if p == null or not is_instance_valid(p) or not p.has_method("apply_back_row_jump_front_zone"):
				continue
			var key := "%d:%d" % [int(team_id), int(p.index)]
			p.call("apply_back_row_jump_front_zone", _back_row_zone_value_at(key, cursor))


## 回放里的名字按 team[team_id][index]["name"/"seat"] 逐段记录。
## 游戏本身会在收到 name 包时更新 player.name_text；这里额外保留一份时间线，
## 用于兜底：某些回放只更新了包里的名字/显示端没刷新时，至少统计面板和头顶名字
## 能按“当前回放进度”显示到最新记录的名字（不会凭空造出回放里没有的名字）。
func _build_name_timeline() -> void:
	_name_timeline.clear()
	if not is_instance_valid(ReplayPlayer):
		return
	var packets = ReplayPlayer.get("_packets")
	if not (packets is Array):
		return
	var last := {}
	for i in range(packets.size()):
		var pk = packets[i]
		if not (pk is Dictionary):
			continue
		var d = (pk as Dictionary).get("d", {})
		if not (d is Dictionary):
			continue
		var data = (d as Dictionary).get("data", {})
		if not (data is Dictionary):
			continue
		var team = (data as Dictionary).get("team", {})
		if not (team is Dictionary):
			continue
		for tid in team:
			var members = team[tid]
			if not (members is Dictionary):
				continue
			for pi in members:
				var info = members[pi]
				if not (info is Dictionary):
					continue
				if not (info.has("name") or info.has("seat")):
					continue
				var key := "%d:%d" % [int(tid), int(pi)]
				var prev: Dictionary = last.get(key, {"name": "", "seat": -1})
				var nm := str(prev.get("name", ""))
				var st := int(prev.get("seat", -1))
				if info.has("name"):
					nm = str(info.get("name", ""))
				if info.has("seat"):
					st = int(info.get("seat", -1))
				if nm == str(prev.get("name", "")) and st == int(prev.get("seat", -1)):
					continue
				last[key] = {"name": nm, "seat": st}
				var arr: Array = _name_timeline.get(key, [])
				arr.append({"i": i, "name": nm, "seat": st})
				_name_timeline[key] = arr


func _name_state(key: String, cursor: int) -> Dictionary:
	var out := {"name": "", "active": false, "seat": -1}
	var arr: Array = _name_timeline.get(key, [])
	for ev in arr:
		if int(ev.get("i", 0)) >= cursor:
			break
		var nm := str(ev.get("name", ""))
		var st := int(ev.get("seat", -1))
		if not nm.is_empty():
			out["name"] = nm
		out["seat"] = st
		out["active"] = st == 1 and not nm.is_empty()
	return out


func _sync_replay_names() -> void:
	if _name_timeline.is_empty() or not is_instance_valid(ReplayPlayer):
		return
	var cursor := int(ReplayPlayer.get("played_count"))
	for team_id in Game.teams:
		var team = Game.teams[team_id]
		if team == null:
			continue
		for player in team.players:
			if player == null or not is_instance_valid(player):
				continue
			var st := _name_state("%d:%d" % [int(team_id), int(player.index)], cursor)
			if bool(st.get("active", false)):
				var want := str(st.get("name", ""))
				if not want.is_empty() and str(player.name_text) != want:
					player.name_text = want


func _restore_replay_player() -> void:
	if is_instance_valid(ReplayPlayer):
		ReplayPlayer.set_physics_process(ReplayPlayer.is_playing)
	_playback_accum = 0.0


## 手动驱动 ReplayPlayer，让播放倍速不完全依赖 Engine.time_scale。
## 只在倍速不是 1.0 时接管；1.0 时交还给游戏自己跑。
func _drive_replay_player() -> void:
	if not is_instance_valid(ReplayPlayer):
		return
	if not ReplayPlayer.is_playing:
		_playback_accum = 0.0
		return
	if absf(_speed - 1.0) < 0.0001:
		_playback_accum = 0.0
		if not ReplayPlayer.is_physics_processing():
			ReplayPlayer.set_physics_process(true)
		return
	# 倍速不是 1.0：关掉游戏自己的每帧推进，我们按累加器喂帧
	if ReplayPlayer.is_physics_processing():
		ReplayPlayer.set_physics_process(false)
	if bool(Game.get("is_stop")):
		return
	if bool(ReplayPlayer.get("_is_dragging")):
		return
	_playback_accum += _speed
	var guard := 0
	while _playback_accum >= 1.0 - FRAME_EPS and ReplayPlayer.is_playing and guard < 32:
		_playback_accum -= 1.0
		ReplayPlayer._physics_process(1.0 / 60.0)
		guard += 1


func _on_speed_selected(index: int) -> void:
	if index < 0 or index >= SPEEDS.size():
		return
	if is_instance_valid(ReplayPlayer) and ReplayPlayer.is_playing:
		_clear_replay_perfect_outlines()
	_speed = _normalize_speed(float(SPEEDS[index]))
	_playback_accum = 0.0
	_save_config()
	print(TAG, " 回放倍速 = ", _speed, "x")


# ============================ 回放列表界面 ============================

func _make_button(text: String, width: float, callback: Callable) -> Button:
	var b := Button.new()
	var sound_script = load("res://Scene/sound_button.gd")
	if sound_script != null:
		b.set_script(sound_script)
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(width, 34)
	b.add_theme_font_size_override("font_size", 16)
	b.pressed.connect(callback)
	return b


func _ensure_list_ui() -> void:
	if not is_instance_valid(GameCanvs):
		return
	if is_instance_valid(_list_panel) and is_instance_valid(_btn_lock) and _btn_lock.is_inside_tree():
		return
	var panel = GameCanvs.find_child("ReplayListPanel", true, false)
	if panel == null:
		return
	var bar = panel.find_child("TitleBar", true, false)
	if bar == null or not (bar is Container):
		return
	_remove_list_controls()
	_list_panel = panel as Control
	_btn_lock = _make_button("锁定", 78, _on_lock_pressed)
	_btn_lock.name = "BR_LockButton"
	_btn_fav = _make_button("收藏", 96, _on_favorite_pressed)
	_btn_fav.name = "BR_FavoriteButton"
	_btn_import = _make_button("导入录像", 96, _on_import_pressed)
	_btn_import.name = "BR_ImportButton"
	_btn_export = _make_button("导出", 96, _on_export_pressed)
	_btn_export.name = "BR_ExportButton"
	_btn_settings = _make_button("设置", 64, _on_settings_pressed)
	_btn_settings.name = "BR_SettingsButton"
	bar.add_child(_btn_lock)
	bar.add_child(_btn_fav)
	bar.add_child(_btn_import)
	bar.add_child(_btn_export)
	bar.add_child(_btn_settings)
	# 收藏筛选放在底部栏：移动端也能一眼看到，且不挤占标题栏。
	var bottom = panel.find_child("BottomBar", true, false)
	if bottom != null and bottom is Container:
		_btn_fav_filter = _make_button("★ 只看收藏", 112, _on_favorites_filter_pressed)
		_btn_fav_filter.name = "BR_FavoriteFilterButton"
		_btn_fav_filter.custom_minimum_size = Vector2(112, 38)
		_btn_fav_filter.tooltip_text = "只显示已收藏的回放"
		(bottom as Container).add_child(_btn_fav_filter)
		var back_btn = bottom.find_child("BackButton", true, false)
		if back_btn != null:
			(bottom as Container).move_child(_btn_fav_filter, back_btn.get_index() + 1)
	if not panel.visibility_changed.is_connected(_on_list_visibility_changed):
		panel.visibility_changed.connect(_on_list_visibility_changed)
	_list_poll_next_ms = 0


func _remove_list_controls() -> void:
	_restore_list_texts()
	for btn in [_btn_lock, _btn_fav, _btn_import, _btn_fav_filter, _btn_export, _btn_settings]:
		if is_instance_valid(btn):
			var parent = btn.get_parent()
			if parent != null:
				parent.remove_child(btn)
			btn.queue_free()
	_btn_lock = null
	_btn_fav = null
	_btn_import = null
	_btn_fav_filter = null
	_btn_export = null
	_btn_settings = null
	_list_panel = null


func _restore_list_texts() -> void:
	if not is_instance_valid(_list_panel):
		return
	var box = _list_panel.get("replay_box")
	if box == null:
		box = _list_panel.find_child("ReplayBox", true, false)
	if box == null:
		return
	for child in box.get_children():
		if child is Button and child.has_meta("br_base_text"):
			child.text = str(child.get_meta("br_base_text"))


func _current_selected_path() -> String:
	if is_instance_valid(_list_panel):
		var selected = _list_panel.get("_selected")
		if selected is Dictionary:
			return str(selected.get("path", ""))
	return ""


func _update_list_ui() -> void:
	if not is_instance_valid(_list_panel) or not is_instance_valid(_btn_lock):
		return
	var path := _current_selected_path()
	_selected_path = path
	var has_selection := not path.is_empty()
	var item := _get_item(path)
	var locked := bool(item.get("locked", false))
	var fav := bool(item.get("favorite", false))
	var forced_lock := fav and locked

	_btn_lock.disabled = not has_selection or forced_lock
	_btn_fav.disabled = not has_selection
	_btn_lock.text = "已锁定" if forced_lock else ("解锁" if locked else "锁定")
	_btn_lock.tooltip_text = "收藏的回放会自动锁定；取消收藏后可手动解锁" if forced_lock else ""
	_btn_fav.text = "取消收藏" if fav else "收藏"
	_btn_export.text = "导出所选" if has_selection else "导出全部"
	_btn_lock.add_theme_color_override("font_color",
		Color(1.0, 0.82, 0.3) if locked else Color(1, 1, 1))
	_btn_fav.add_theme_color_override("font_color",
		Color(1.0, 0.82, 0.3) if fav else Color(1, 1, 1))
	if is_instance_valid(_btn_import):
		_btn_import.disabled = false
		_btn_import.tooltip_text = "从外部选择 .bin 回放导入到游戏回放目录"
	if is_instance_valid(_btn_fav_filter):
		_btn_fav_filter.text = "显示全部" if _favorites_only else "★ 只看收藏"
		_btn_fav_filter.tooltip_text = "当前只显示收藏，点击恢复全部回放" if _favorites_only else "只显示已收藏的回放"
		_btn_fav_filter.add_theme_color_override("font_color",
			Color(1.0, 0.82, 0.3) if _favorites_only else Color(1, 1, 1))

	if not _list_panel.visible:
		return
	_apply_favorites_filter()
	var box = _list_panel.get("replay_box")
	if box == null:
		box = _list_panel.find_child("ReplayBox", true, false)
	if box == null:
		return
	for child in box.get_children():
		if not (child is Button):
			continue
		var entry = child.get_meta("entry", {})
		if not (entry is Dictionary):
			continue
		if not child.has_meta("br_base_text"):
			child.set_meta("br_base_text", child.text)
		var entry_path := str(entry.get("path", ""))
		var entry_item := _get_item(entry_path)
		var prefix := ""
		if bool(entry_item.get("locked", false)):
			prefix += "🔒 "
		if bool(entry_item.get("favorite", false)):
			prefix += "★ "
		var new_text := prefix + str(child.get_meta("br_base_text"))
		if child.text != new_text:
			child.text = new_text


func _on_list_visibility_changed() -> void:
	if is_instance_valid(_list_panel) and _list_panel.visible:
		_apply_favorites_filter()


func _clear_list_selection() -> void:
	if not is_instance_valid(_list_panel):
		return
	_list_panel.set("_selected", {})
	var box = _list_panel.get("replay_box")
	if box == null:
		box = _list_panel.find_child("ReplayBox", true, false)
	if box != null:
		for child in box.get_children():
			if child is Button:
				for style_name: String in ["normal", "hover", "pressed"]:
					child.remove_theme_stylebox_override(style_name)
	if _list_panel.has_method("_update_buttons"):
		_list_panel.call("_update_buttons")
	_selected_path = ""


func _apply_favorites_filter() -> void:
	if not is_instance_valid(_list_panel):
		return
	var box = _list_panel.get("replay_box")
	if box == null:
		box = _list_panel.find_child("ReplayBox", true, false)
	if box == null:
		return
	var visible_count := 0
	var total_count := 0
	for child in box.get_children():
		if not (child is Button):
			continue
		total_count += 1
		var entry = child.get_meta("entry", {})
		var path := ""
		if entry is Dictionary:
			path = str(entry.get("path", ""))
		var fav := bool(_get_item(path).get("favorite", false)) if not path.is_empty() else false
		var hide := _favorites_only and not fav
		child.visible = not hide
		if not hide:
			visible_count += 1
	var empty = _list_panel.get("empty_label")
	if empty == null:
		empty = _list_panel.find_child("EmptyLabel", true, false)
	var scroll = _list_panel.get("scroll")
	if scroll == null:
		scroll = _list_panel.find_child("ScrollContainer", true, false)
	if _favorites_only:
		if empty is Label:
			(empty as Label).text = FAV_FILTER_EMPTY
			(empty as Label).visible = visible_count == 0
		if scroll is Control:
			(scroll as Control).visible = visible_count > 0
	else:
		if empty is Label and (empty as Label).text == FAV_FILTER_EMPTY:
			(empty as Label).text = tr("MsgNoReplay")
		if empty is Label:
			(empty as Label).visible = total_count == 0
		if scroll is Control:
			(scroll as Control).visible = total_count > 0


func _on_favorites_filter_pressed() -> void:
	_favorites_only = not _favorites_only
	_clear_list_selection()
	_apply_favorites_filter()
	_list_poll_next_ms = 0


func _on_lock_pressed() -> void:
	var path := _current_selected_path()
	if path.is_empty():
		return
	var item := _get_item(path)
	if bool(item.get("favorite", false)):
		# 收藏即锁定；旧配置里的“收藏但未锁定”也在这里补上。
		if not bool(item.get("locked", false)):
			_set_item(path, "locked", true)
		_show_message("收藏的回放会自动锁定；取消收藏后可手动解锁", Color(0.23, 0.35, 0.44))
		_list_poll_next_ms = 0
		return
	_set_item(path, "locked", not bool(item.get("locked", false)))
	_list_poll_next_ms = 0


func _on_favorite_pressed() -> void:
	var path := _current_selected_path()
	if path.is_empty():
		return
	var item := _get_item(path)
	var new_favorite := not bool(item.get("favorite", false))
	item["favorite"] = new_favorite
	if new_favorite:
		# 收藏回放时自动锁定，确保不会被保存上限清理掉。
		item["locked"] = true
	_items[path.get_file()] = item
	_save_config()
	if _favorites_only and not new_favorite:
		_clear_list_selection()
	if is_instance_valid(_list_panel) and _list_panel.visible:
		_apply_favorites_filter()
	_show_message(
		"已收藏并锁定" if new_favorite else "已取消收藏（仍保持锁定，可手动解锁）",
		Color(0.23, 0.35, 0.44) if new_favorite else Color(0.35, 0.3, 0.2))
	_list_poll_next_ms = 0


# ============================ 回放导入 ============================

func _on_import_pressed() -> void:
	if is_instance_valid(_import_dialog):
		_import_dialog.popup_centered_ratio(0.85)
		return
	var dlg := FileDialog.new()
	dlg.name = "BR_ImportDialog"
	dlg.title = "导入录像（选择 .bin 回放文件）"
	dlg.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	dlg.access = FileDialog.ACCESS_FILESYSTEM
	dlg.filters = PackedStringArray(["*.bin ; 回放文件"])
	# 兼容不同 Godot 版本：支持原生文件选择器的平台优先用原生（手机可用系统文件管理器）。
	dlg.set("use_native_dialog", true)
	dlg.file_selected.connect(_on_import_file_selected)
	dlg.canceled.connect(_on_import_dialog_canceled)
	get_tree().root.add_child(dlg)
	_import_dialog = dlg
	var start_dir := _destination_dir()
	if start_dir.is_empty() or not DirAccess.dir_exists_absolute(start_dir):
		start_dir = OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS, false)
	if start_dir.is_empty() or not DirAccess.dir_exists_absolute(start_dir):
		start_dir = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS, false)
	if not start_dir.is_empty() and DirAccess.dir_exists_absolute(start_dir):
		dlg.current_dir = start_dir
	dlg.popup_centered_ratio(0.85)


func _on_import_file_selected(path: String) -> void:
	if is_instance_valid(_import_dialog):
		_import_dialog.hide()
	_import_replay_file(path)


func _on_import_dialog_canceled() -> void:
	if is_instance_valid(_import_dialog):
		_import_dialog.hide()


func _close_import_dialog() -> void:
	if is_instance_valid(_import_dialog):
		var parent = _import_dialog.get_parent()
		if parent != null:
			parent.remove_child(_import_dialog)
		_import_dialog.queue_free()
	_import_dialog = null


func _import_replay_file(src_path: String) -> bool:
	src_path = str(src_path).strip_edges()
	if src_path.is_empty():
		_show_message("没有选择回放文件", Color(0.55, 0.2, 0.2))
		return false
	if not _is_valid_replay_file(src_path):
		_show_message("不是有效的回放文件（.bin）", Color(0.55, 0.2, 0.2))
		return false
	var dir_path := _replay_dir()
	DirAccess.make_dir_recursive_absolute(dir_path)
	if src_path.get_base_dir() == dir_path:
		_favorites_only = false
		_refresh_list_after_import()
		_show_message("该回放已经在游戏回放目录里", Color(0.35, 0.3, 0.2))
		return false
	var dest_name := _make_import_dest_name()
	var dest_path := dir_path.path_join(dest_name)
	if not _copy_file(src_path, dest_path):
		_show_message("导入失败：无法写入回放目录", Color(0.55, 0.2, 0.2))
		return false
	# 处理标题：游戏侧标题文件是 <回放路径>.title，例如 replay_xxx.bin.title；
	# 也兼容外部整理成 <回放文件名>.title 的命名。
	var title_src := src_path + ".title"
	if not FileAccess.file_exists(title_src):
		var alt_title := src_path.get_basename() + ".title"
		if FileAccess.file_exists(alt_title):
			title_src = alt_title
	var title_copied := false
	var title_text := ""
	if FileAccess.file_exists(title_src):
		if _copy_file(title_src, dest_path + ".title"):
			title_copied = true
			var title_file := FileAccess.open(dest_path + ".title", FileAccess.READ)
			if title_file != null:
				title_text = title_file.get_as_text().strip_edges()
				title_file.close()
	# 隐藏技巧数据侧车：有就静默带入；界面不显示、不影响播放。
	var skills_src := src_path + ".skills.json"
	if not FileAccess.file_exists(skills_src):
		var alt_skills := src_path.get_basename() + ".skills.json"
		if FileAccess.file_exists(alt_skills):
			skills_src = alt_skills
	if FileAccess.file_exists(skills_src):
		_copy_file(skills_src, dest_path + ".skills.json")
	_favorites_only = false
	_refresh_list_after_import()
	var shown := title_text if not title_text.is_empty() else dest_name
	var suffix := "（已带入标题）" if title_copied else ""
	_show_message("已导入回放：%s%s" % [shown, suffix], Color(0.2, 0.42, 0.3))
	print(TAG, " 已导入回放：", dest_path, " title=", title_text)
	return true


func _make_import_dest_name() -> String:
	var stamp := Time.get_datetime_string_from_system()
	stamp = stamp.replace(":", "").replace("-", "").replace("T", "_")
	var dir_path := _replay_dir()
	var base := "replay_import_" + stamp
	var candidate := base + ".bin"
	var index := 1
	while FileAccess.file_exists(dir_path.path_join(candidate)):
		index += 1
		candidate = "%s_%d.bin" % [base, index]
	return candidate


func _is_valid_replay_file(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var ok := false
	if file.get_length() >= 8:
		# FileAccess.store_var 的格式：4 字节长度 + Godot Variant 类型（Dictionary=27）。
		var meta_len := file.get_32()
		var variant_type := file.get_32()
		ok = variant_type == 27 and meta_len > 0 and meta_len <= 100000000
	file.close()
	return ok


func _refresh_list_after_import() -> void:
	_list_poll_next_ms = 0
	if is_instance_valid(_list_panel) and _list_panel.has_method("_refresh"):
		_list_panel.call("_refresh")
	_apply_favorites_filter()


# ============================ 回放导出 ============================

func _on_export_pressed() -> void:
	var path := _current_selected_path()
	if path.is_empty():
		_export_all_replays()
	else:
		_export_selected(path)


func _export_selected(path: String) -> void:
	_export_replay_units([path])


func _export_all_replays() -> void:
	var units := _list_saved_replay_paths()
	if units.is_empty():
		_show_message("没有可导出的回放，请先开启录制并打一局", Color(0.55, 0.2, 0.2))
		return
	_export_replay_units(units)


func _list_saved_replay_paths() -> Array:
	var dir_path := _replay_dir()
	var out: Array = []
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return out
	for file_name in dir.get_files():
		if file_name.begins_with("replay_") and file_name.ends_with(".bin"):
			out.append(dir_path.path_join(file_name))
	out.sort()
	return out


func _associated_replay_files(path: String) -> Array:
	var files: Array = [path]
	var title_path := path + ".title"
	if FileAccess.file_exists(title_path):
		files.append(title_path)
	var skills_path := path + ".skills.json"
	if FileAccess.file_exists(skills_path):
		files.append(skills_path)
	return files


## 导出以“局”为单位：每局必须把 .bin 及存在的 .title/.skills.json 全部复制并校验成功。
## 提示按“局数 + 文件类型”计数，不再把 sidecar/title 混称为回放。
func _export_replay_units(units: Array) -> Dictionary:
	var result := {
		"replays_ok": 0, "replays_failed": 0, "files_ok": 0, "files_failed": 0,
		"bins": 0, "skills": 0, "titles": 0, "exported_units": [],
		"message": "", "dest_dir": "",
	}
	if units.is_empty():
		_show_message("没有可导出的回放", Color(0.55, 0.2, 0.2))
		return result
	var dest_dir := _destination_dir()
	if dest_dir.is_empty():
		_show_message("找不到可写入的导出目录", Color(0.55, 0.2, 0.2))
		return result
	var mk_err := DirAccess.make_dir_recursive_absolute(dest_dir)
	if mk_err != OK and not DirAccess.dir_exists_absolute(dest_dir):
		_show_message("无法创建导出目录：" + dest_dir, Color(0.55, 0.2, 0.2))
		return result
	result["dest_dir"] = dest_dir
	var replays_ok := 0
	var replays_failed := 0
	var files_ok := 0
	var files_failed := 0
	var bins := 0
	var skills := 0
	var titles := 0
	var exported_units: Array = []
	var failed_any := false
	for unit in units:
		var unit_path := str(unit)
		if not FileAccess.file_exists(unit_path):
			replays_failed += 1
			files_failed += 1
			failed_any = true
			continue
		var unit_ok := true
		for src_file in _associated_replay_files(unit_path):
			var src_path := str(src_file)
			var dst_path := dest_dir.path_join(src_path.get_file())
			if _copy_file(src_path, dst_path):
				files_ok += 1
				if src_path.ends_with(".skills.json"):
					skills += 1
				elif src_path.ends_with(".title"):
					titles += 1
				else:
					bins += 1
			else:
				files_failed += 1
				unit_ok = false
				failed_any = true
				print(TAG, " 导出失败：", src_path)
		if unit_ok:
			replays_ok += 1
			exported_units.append(unit_path)
		else:
			replays_failed += 1
	result["replays_ok"] = replays_ok
	result["replays_failed"] = replays_failed
	result["files_ok"] = files_ok
	result["files_failed"] = files_failed
	result["bins"] = bins
	result["skills"] = skills
	result["titles"] = titles
	result["exported_units"] = exported_units
	if replays_ok == 0:
		var fail_text := "导出失败：没有回放被完整写出，本地回放未删除。\n目录：" + dest_dir
		_show_message(fail_text, Color(0.55, 0.2, 0.2))
		result["message"] = fail_text
		print(TAG, " ", fail_text.replace("\n", " | "))
		return result
	var parts: Array[String] = []
	if bins > 0:
		parts.append("%d 个 .bin" % bins)
	if skills > 0:
		parts.append("%d 个 .skills.json" % skills)
	if titles > 0:
		parts.append("%d 个 .title" % titles)
	if parts.is_empty():
		parts.append("0 个文件")
	var text := ""
	if not failed_any:
		text = "已导出 %d 局回放（共 %d 个文件：%s）\n%s" % [replays_ok, files_ok, "、".join(parts), dest_dir]
	else:
		text = "已导出 %d 局回放（已复制 %d 个文件：%s）；另有 %d 局未完整导出、%d 个文件失败\n%s" % [replays_ok, files_ok, "、".join(parts), replays_failed, files_failed, dest_dir]
	if _auto_delete_after_export:
		if failed_any:
			text += "\n导出存在失败，已保留全部本地回放（未自动删除）。"
			print(TAG, " 导出部分失败，自动删除已取消：kept_all=true failed_units=", replays_failed, " failed_files=", files_failed)
		else:
			text += "\n" + _auto_delete_exported(exported_units)
	result["message"] = text
	print(TAG, " 导出完成：replays_ok=", replays_ok, " replays_failed=", replays_failed, " files_ok=", files_ok, " files_failed=", files_failed, " bins=", bins, " skills=", skills, " titles=", titles, " auto_delete=", _auto_delete_after_export)
	_show_message(text, Color(0.8, 0.55, 0.2) if failed_any else Color(0.23, 0.35, 0.44))
	print(TAG, " 导出提示：", text.replace("\n", " | "))
	return result


func _is_safe_replay_path(path: String) -> bool:
	if path.is_empty():
		return false
	var norm := path.simplify_path()
	var dir_norm := _replay_dir().simplify_path().trim_suffix("/")
	var parent_norm := norm.get_base_dir().trim_suffix("/")
	if parent_norm != dir_norm:
		return false
	var file_name := norm.get_file()
	return file_name.begins_with("replay_") and file_name.ends_with(".bin")


func _is_replay_playing_path(path: String) -> bool:
	if not is_instance_valid(ReplayPlayer):
		return false
	var active_path := str(ReplayPlayer.get("path"))
	if active_path.is_empty():
		return false
	var active := bool(ReplayPlayer.get("is_playing")) or bool(ReplayPlayer.get("ended"))
	return active and active_path.simplify_path() == path.simplify_path()


func _is_replay_protected(path: String) -> bool:
	var item := _get_item(path)
	return bool(item.get("locked", false)) or bool(item.get("favorite", false))


## 删除一局：先删 sidecar/title，最后删 .bin；任何一步失败则保留 .bin 并报告失败。
## 返回 ok=true 才表示该局所有存在的关联文件都删干净，调用方才从配置/列表移除。
func _delete_replay_unit(path: String) -> Dictionary:
	var result := {"ok": false, "removed": 0, "bytes": 0, "failed": []}
	if not _is_safe_replay_path(path) or not FileAccess.file_exists(path):
		return result
	var related: Array = [path + ".skills.json", path + ".title", path]
	var failed: Array = []
	var removed := 0
	var bytes := 0
	var all_ok := true
	for item in related:
		var full_path := str(item)
		if not FileAccess.file_exists(full_path):
			continue
		var read_file := FileAccess.open(full_path, FileAccess.READ)
		var file_size := read_file.get_length() if read_file != null else 0
		if read_file != null:
			read_file.close()
		if DirAccess.remove_absolute(full_path) == OK:
			removed += 1
			bytes += file_size
		else:
			all_ok = false
			failed.append(full_path.get_file())
			print(TAG, " 删除失败：", full_path)
			break
	result["ok"] = all_ok and not FileAccess.file_exists(path)
	result["removed"] = removed
	result["bytes"] = bytes
	result["failed"] = failed
	return result


func _auto_delete_exported(exported_units: Array) -> String:
	var deleted := 0
	var protected_count := 0
	var active_count := 0
	var failed_count := 0
	var freed_bytes := 0
	var config_dirty := false
	for src in exported_units:
		var path := str(src)
		if not _is_safe_replay_path(path):
			failed_count += 1
			continue
		if _is_replay_playing_path(path):
			active_count += 1
			continue
		if _is_replay_protected(path):
			protected_count += 1
			continue
		var res := _delete_replay_unit(path)
		if bool(res.get("ok", false)):
			deleted += 1
			freed_bytes += int(res.get("bytes", 0))
			_items.erase(path.get_file())
			config_dirty = true
		else:
			failed_count += 1
	if config_dirty:
		_save_config()
	_refresh_replay_list()
	var kept := protected_count + active_count + failed_count
	var text := "导出后自动删除：已删除 %d 局未锁定本地回放（释放 %s）" % [deleted, str(ReplayRecorder.format_size(freed_bytes))]
	var reasons: Array[String] = []
	if protected_count > 0:
		reasons.append("锁定/收藏 %d 局" % protected_count)
	if active_count > 0:
		reasons.append("正在播放 %d 局" % active_count)
	if failed_count > 0:
		reasons.append("删除失败 %d 局" % failed_count)
	if kept > 0:
		text += "；保留 %d 局（%s）" % [kept, "、".join(reasons)]
	print(TAG, " 自动删除：deleted=", deleted, " kept_protected=", protected_count, " kept_active=", active_count, " failed=", failed_count, " freed_bytes=", freed_bytes)
	return text


func _refresh_replay_list() -> void:
	_selected_path = ""
	_list_poll_next_ms = 0
	if not is_instance_valid(_list_panel):
		return
	_clear_list_selection()
	if _list_panel.has_method("_refresh"):
		_list_panel.call("_refresh")
	_apply_favorites_filter()


func _collect_delete_unlocked_plan() -> Dictionary:
	var to_delete: Array = []
	var protected_paths: Array = []
	var active_paths: Array = []
	for path in _list_saved_replay_paths():
		var replay_path := str(path)
		if _is_replay_playing_path(replay_path):
			active_paths.append(replay_path)
		elif _is_replay_protected(replay_path):
			protected_paths.append(replay_path)
		else:
			to_delete.append(replay_path)
	return {"to_delete": to_delete, "protected": protected_paths, "active": active_paths}


func _replay_units_size(paths: Array) -> int:
	var total := 0
	for path in paths:
		for f in _associated_replay_files(str(path)):
			var file := FileAccess.open(str(f), FileAccess.READ)
			if file != null:
				total += file.get_length()
				file.close()
	return total


func _close_delete_all_dialog() -> void:
	if is_instance_valid(_delete_all_dialog):
		_delete_all_dialog.queue_free()
	_delete_all_dialog = null


## 设置里的“删除全部未锁定回放”：先算清单，再弹二次确认；取消不删。
func _on_delete_unlocked_pressed() -> void:
	var plan := _collect_delete_unlocked_plan()
	var to_delete: Array = plan["to_delete"]
	var protected_paths: Array = plan["protected"]
	var active_paths: Array = plan["active"]
	if to_delete.is_empty():
		var none_text := "没有可删除的未锁定回放"
		if not protected_paths.is_empty():
			none_text += "（锁定/收藏 %d 局受保护）" % protected_paths.size()
		if not active_paths.is_empty():
			none_text += "（正在播放 %d 局保留）" % active_paths.size()
		_show_message(none_text, Color(0.23, 0.35, 0.44))
		return
	_close_delete_all_dialog()
	_close_settings()
	var size_text := str(ReplayRecorder.format_size(_replay_units_size(to_delete)))
	var detail := "将删除 %d 局未锁定回放（约 %s），并清理对应的 .skills.json / .title。\n锁定/收藏的回放不会删除" % [to_delete.size(), size_text]
	if not active_paths.is_empty():
		detail += "；正在播放的 %d 局也会保留" % active_paths.size()
	detail += "。\n此操作不可恢复；已导出到其他文件夹的副本不受影响。"
	var dialog := ConfirmationDialog.new()
	dialog.name = "BR_DeleteAllDialog"
	dialog.title = "删除全部未锁定回放"
	dialog.dialog_text = detail
	dialog.ok_button_text = "确认删除"
	dialog.cancel_button_text = "取消"
	dialog.confirmed.connect(_on_delete_unlocked_confirmed)
	dialog.canceled.connect(_on_delete_unlocked_canceled)
	get_tree().root.add_child(dialog)
	_delete_all_dialog = dialog
	dialog.popup_centered(Vector2i(560, 0))
	print(TAG, " 清理确认：to_delete=", to_delete.size(), " protected=", protected_paths.size(), " active=", active_paths.size(), " bytes=", _replay_units_size(to_delete))


func _on_delete_unlocked_canceled() -> void:
	_close_delete_all_dialog()
	_show_message("已取消删除，没有删除任何回放", Color(0.23, 0.35, 0.44))
	print(TAG, " 清理取消：未删除任何文件")


func _on_delete_unlocked_confirmed() -> void:
	_close_delete_all_dialog()
	_delete_all_unlocked_replays()


func _delete_all_unlocked_replays() -> Dictionary:
	var plan := _collect_delete_unlocked_plan()
	var to_delete: Array = plan["to_delete"]
	var protected_paths: Array = plan["protected"]
	var active_paths: Array = plan["active"]
	var deleted := 0
	var failed := 0
	var freed_bytes := 0
	var config_dirty := false
	for path in to_delete:
		var replay_path := str(path)
		var res := _delete_replay_unit(replay_path)
		if bool(res.get("ok", false)):
			deleted += 1
			freed_bytes += int(res.get("bytes", 0))
			_items.erase(replay_path.get_file())
			config_dirty = true
		else:
			failed += 1
	if config_dirty:
		_save_config()
	_refresh_replay_list()
	var text := ""
	if failed == 0:
		text = "已删除 %d 局未锁定回放（释放 %s）" % [deleted, str(ReplayRecorder.format_size(freed_bytes))]
	else:
		text = "已删除 %d 局未锁定回放（释放 %s）；另有 %d 局删除失败，仍保留在列表中" % [deleted, str(ReplayRecorder.format_size(freed_bytes)), failed]
	var kept: Array[String] = []
	if not protected_paths.is_empty():
		kept.append("锁定/收藏 %d 局已保留" % protected_paths.size())
	if not active_paths.is_empty():
		kept.append("正在播放 %d 局已保留" % active_paths.size())
	if not kept.is_empty():
		text += "（%s）" % "；".join(kept)
	if deleted == 0 and failed == 0:
		text = "没有可删除的未锁定回放"
	print(TAG, " 清理完成：deleted=", deleted, " failed=", failed, " kept_protected=", protected_paths.size(), " kept_active=", active_paths.size(), " freed_bytes=", freed_bytes)
	_show_message(text, Color(0.55, 0.2, 0.2) if failed > 0 else Color(0.23, 0.35, 0.44))
	print(TAG, " 清理提示：", text)
	return {"deleted": deleted, "failed": failed, "freed_bytes": freed_bytes, "kept_protected": protected_paths.size(), "kept_active": active_paths.size(), "message": text}


func _destination_dir() -> String:
	var override_dir := OS.get_environment(EXPORT_DIR_ENV).strip_edges()
	if not override_dir.is_empty():
		return override_dir.path_join(EXPORT_SUBDIR)
	# Android：shared_storage=false 返回应用外部目录，不需要存储权限
	var root := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS, false)
	if root.is_empty():
		root = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS, false)
	if root.is_empty():
		root = ProjectSettings.globalize_path("user://")
	if root.is_empty():
		return ""
	return root.path_join(EXPORT_SUBDIR)


func _copy_file(src: String, dst: String) -> bool:
	if src.simplify_path() == dst.simplify_path():
		return false
	var src_file := FileAccess.open(src, FileAccess.READ)
	if src_file == null:
		return false
	var dst_file := FileAccess.open(dst, FileAccess.WRITE)
	if dst_file == null:
		src_file.close()
		return false
	var total := src_file.get_length()
	var written := 0
	while written < total:
		var want := mini(COPY_CHUNK, total - written)
		var chunk := src_file.get_buffer(want)
		if chunk.is_empty():
			break
		dst_file.store_buffer(chunk)
		written += chunk.size()
	var ok := written == total
	src_file.close()
	dst_file.close()
	if not ok:
		if FileAccess.file_exists(dst):
			DirAccess.remove_absolute(dst)
		return false
	# 复制完成后按 SHA-256 校验目的文件；校验失败视为导出失败，调用方不会删本地回放。
	var src_hash := FileAccess.get_sha256(src)
	var dst_hash := FileAccess.get_sha256(dst)
	if src_hash.is_empty() or dst_hash.is_empty() or src_hash != dst_hash:
		print(TAG, " 复制校验失败：", src, " -> ", dst)
		if FileAccess.file_exists(dst):
			DirAccess.remove_absolute(dst)
		return false
	if not FileAccess.file_exists(dst):
		return false
	return true


func _show_message(text: String, color: Color) -> void:
	ShowMessage.show_message(text, "Normal", color)


# ============================ 设置界面 ============================

func _on_settings_pressed() -> void:
	if is_instance_valid(_settings_layer):
		return
	_open_settings_ui()


func _open_settings_ui() -> void:
	var layer := CanvasLayer.new()
	layer.name = "BR_SettingsLayer"
	layer.layer = 130
	get_tree().root.add_child(layer)
	_settings_layer = layer

	var root := Control.new()
	root.name = "BR_SettingsRoot"
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(root)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.72)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(500, 0)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.07, 0.09, 0.13, 0.97)
	style.border_color = Color(0.35, 0.78, 1.0, 0.5)
	style.set_border_width_all(2)
	style.set_corner_radius_all(10)
	style.content_margin_left = 24
	style.content_margin_right = 24
	style.content_margin_top = 18
	style.content_margin_bottom = 18
	panel.add_theme_stylebox_override("panel", style)
	center.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 12)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "回放设置"
	title.add_theme_font_size_override("font_size", 24)
	vbox.add_child(title)

	var auto_label := Label.new()
	auto_label.text = "自动录制：已开启"
	auto_label.add_theme_font_size_override("font_size", 16)
	auto_label.add_theme_color_override("font_color", Color(0.75, 0.9, 1.0))
	vbox.add_child(auto_label)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	vbox.add_child(row)
	var lim_label := Label.new()
	lim_label.text = "保存回放数量上限"
	lim_label.add_theme_font_size_override("font_size", 18)
	row.add_child(lim_label)
	var spin := SpinBox.new()
	spin.min_value = 1
	spin.max_value = MAX_LIMIT
	spin.step = 1
	spin.value = _max_replays
	spin.custom_minimum_size = Vector2(150, 40)
	var line_edit = spin.get_line_edit()
	if line_edit != null:
		line_edit.add_theme_font_size_override("font_size", 18)
	row.add_child(spin)
	_settings_spin = spin

	var hint := Label.new()
	hint.text = "超过上限时自动删除最老的未锁定回放；\n锁定的回放不会被自动删除。"
	hint.add_theme_font_size_override("font_size", 14)
	hint.add_theme_color_override("font_color", Color(0.72, 0.76, 0.84))
	vbox.add_child(hint)

	var auto_del_check := CheckButton.new()
	auto_del_check.name = "BR_AutoDeleteCheck"
	auto_del_check.text = "导出成功后，自动删除本地未锁定的回放"
	auto_del_check.button_pressed = _auto_delete_after_export
	auto_del_check.add_theme_font_size_override("font_size", 17)
	auto_del_check.tooltip_text = "默认关闭。只有本次导出的每个文件都复制并校验成功，才删除对应的未锁定本地回放。"
	vbox.add_child(auto_del_check)
	_settings_auto_delete = auto_del_check

	var auto_hint := Label.new()
	auto_hint.text = "默认关闭。开启后：仅删除本次完整导出成功的未锁定回放及其\n.skills.json/.title；锁定/收藏、正在播放、导出失败时不删。"
	auto_hint.add_theme_font_size_override("font_size", 14)
	auto_hint.add_theme_color_override("font_color", Color(0.72, 0.76, 0.84))
	vbox.add_child(auto_hint)

	var sep := HSeparator.new()
	vbox.add_child(sep)
	var clean_title := Label.new()
	clean_title.text = "清理本地回放"
	clean_title.add_theme_font_size_override("font_size", 18)
	vbox.add_child(clean_title)
	var clean_hint := Label.new()
	clean_hint.text = "一键删除全部未锁定、未收藏的回放，并清理对应 .skills.json/.title。\n锁定/收藏与正在播放的回放会保留；已导出的副本不受影响。"
	clean_hint.add_theme_font_size_override("font_size", 13)
	clean_hint.add_theme_color_override("font_color", Color(0.72, 0.76, 0.84))
	vbox.add_child(clean_hint)
	var clean_row := HBoxContainer.new()
	clean_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	vbox.add_child(clean_row)
	var clean_btn := _make_button("删除全部未锁定回放…", 230, _on_delete_unlocked_pressed)
	clean_btn.name = "BR_CleanupButton"
	clean_btn.custom_minimum_size = Vector2(230, 40)
	clean_btn.add_theme_color_override("font_color", Color(1.0, 0.68, 0.62))
	clean_row.add_child(clean_btn)

	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 12)
	vbox.add_child(buttons)
	var save_btn := _make_button("保存", 110, _on_settings_save)
	save_btn.custom_minimum_size = Vector2(110, 40)
	buttons.add_child(save_btn)
	var cancel_btn := _make_button("取消", 110, _close_settings)
	cancel_btn.custom_minimum_size = Vector2(110, 40)
	buttons.add_child(cancel_btn)


func _on_settings_save() -> void:
	var value := _max_replays
	if is_instance_valid(_settings_spin):
		value = clampi(int(_settings_spin.value), 1, MAX_LIMIT)
	_max_replays = value
	if is_instance_valid(_settings_auto_delete):
		_auto_delete_after_export = bool(_settings_auto_delete.button_pressed)
	_save_config()
	if _recorder_swapped:
		var rec = get_node_or_null("/root/ReplayRecorder")
		if rec != null and rec.has_method("_prune_old_files"):
			rec.call("_prune_old_files")
	if is_instance_valid(_list_panel) and _list_panel.has_method("_refresh"):
		_list_panel.call("_refresh")
	_close_settings()
	_show_message("设置已保存：上限 %d 局；导出后自动删除：%s" % [_max_replays, "已开启" if _auto_delete_after_export else "已关闭"], Color(0.23, 0.35, 0.44))


func _close_settings() -> void:
	if is_instance_valid(_settings_layer):
		_settings_layer.queue_free()
	_settings_layer = null
	_settings_spin = null
	_settings_auto_delete = null


# ============================ 回放进度条界面 ============================

func _ensure_replay_bar_ui() -> void:
	if is_instance_valid(_replay_bar) and is_instance_valid(_speed_option) and _speed_option.is_inside_tree():
		return
	if not is_instance_valid(GameCanvs):
		return
	var bar = GameCanvs.find_child("ReplayBar", true, false)
	if bar == null:
		return
	_remove_bar_controls()
	_replay_bar = bar as Control
	var progress_bar = bar.get("progress")
	if progress_bar is Range and not progress_bar.value_changed.is_connected(_on_replay_progress_scrubbed):
		progress_bar.value_changed.connect(_on_replay_progress_scrubbed)
	var hbox = bar.find_child("HBox", true, false)
	if hbox == null or not (hbox is HBoxContainer):
		_replay_bar = null
		return
	var box := hbox as HBoxContainer
	var exit_btn = box.find_child("ExitButton", true, false)
	var insert_index: int = exit_btn.get_index() if exit_btn != null else box.get_child_count()

	var opt := OptionButton.new()
	opt.name = "BR_SpeedOption"
	opt.focus_mode = Control.FOCUS_NONE
	opt.custom_minimum_size = Vector2(86, 40)
	opt.add_theme_font_size_override("font_size", 16)
	opt.tooltip_text = "回放倍速"
	for label in SPEED_LABELS:
		opt.add_item(str(label))
	opt.select(_speed_index())
	opt.item_selected.connect(_on_speed_selected)
	box.add_child(opt)
	box.move_child(opt, insert_index)
	insert_index += 1
	_speed_option = opt

	var sb := _make_button("统计", 78, _on_stats_toggle_pressed)
	sb.name = "BR_StatsButton"
	sb.custom_minimum_size = Vector2(78, 40)
	sb.text = "隐藏统计" if _stats_visible else "统计"
	box.add_child(sb)
	box.move_child(sb, insert_index)
	_stats_btn = sb


func _remove_bar_controls() -> void:
	for ctrl in [_speed_option, _stats_btn]:
		if is_instance_valid(ctrl):
			var parent = ctrl.get_parent()
			if parent != null:
				parent.remove_child(ctrl)
			ctrl.queue_free()
	_speed_option = null
	_stats_btn = null
	_replay_bar = null


func _on_stats_toggle_pressed() -> void:
	_stats_visible = not _stats_visible
	if is_instance_valid(_stats_btn):
		_stats_btn.text = "隐藏统计" if _stats_visible else "统计"
	_update_stats_visibility()


# ============================ 回放技术统计 ============================

func _ensure_stats_ui() -> void:
	if is_instance_valid(_stats_layer):
		return
	var layer := CanvasLayer.new()
	layer.name = "BR_StatsLayer"
	layer.layer = 115
	get_tree().root.add_child(layer)
	_stats_layer = layer

	var root := Control.new()
	root.name = "BR_StatsRoot"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(root)
	_stats_root = root

	var panel := PanelContainer.new()
	panel.name = "BR_StatsPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(12, 12)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.06, 0.1, 0.84)
	style.border_color = Color(0.35, 0.78, 1.0, 0.55)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.content_margin_left = 12
	style.content_margin_right = 12
	style.content_margin_top = 8
	style.content_margin_bottom = 8
	panel.add_theme_stylebox_override("panel", style)
	root.add_child(panel)
	_stats_panel = panel

	var vbox := VBoxContainer.new()
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_theme_constant_override("separation", 4)
	panel.add_child(vbox)

	var header := HBoxContainer.new()
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_theme_constant_override("separation", 8)
	vbox.add_child(header)
	var team1 := Label.new()
	team1.text = "队伍 1"
	team1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	team1.add_theme_font_size_override("font_size", 15)
	team1.add_theme_color_override("font_color", Color(0.55, 0.8, 1.0))
	team1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(team1)
	_stats_score_label = Label.new()
	_stats_score_label.text = "0 : 0"
	_stats_score_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stats_score_label.add_theme_font_size_override("font_size", 22)
	_stats_score_label.add_theme_color_override("font_color", Color(1, 1, 1))
	_stats_score_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	header.add_child(_stats_score_label)
	var team2 := Label.new()
	team2.text = "队伍 2"
	team2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	team2.add_theme_font_size_override("font_size", 15)
	team2.add_theme_color_override("font_color", Color(1.0, 0.72, 0.55))
	team2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	team2.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	header.add_child(team2)

	var sep := HSeparator.new()
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(sep)

	_stats_grid = GridContainer.new()
	_stats_grid.columns = 7
	_stats_grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stats_grid.add_theme_constant_override("h_separation", 8)
	_stats_grid.add_theme_constant_override("v_separation", 2)
	vbox.add_child(_stats_grid)

	layer.visible = false
	_stats_signature = ""
	_stats_rows.clear()
	_stats_path = ""
	_attack_events.clear()


func _destroy_stats_ui() -> void:
	if is_instance_valid(_stats_layer):
		_stats_layer.queue_free()
	_stats_layer = null
	_stats_root = null
	_stats_panel = null
	_stats_score_label = null
	_stats_grid = null
	_stats_signature = ""
	_stats_rows.clear()
	_stats_path = ""
	_attack_events.clear()


func _update_stats_visibility() -> void:
	if not is_instance_valid(_stats_layer):
		return
	var show := false
	if is_instance_valid(ReplayPlayer):
		var in_replay := bool(Game.get("in_replay_session")) \
			or ReplayPlayer.is_playing or ReplayPlayer.ended
		show = _stats_visible and in_replay \
			and not str(ReplayPlayer.get("path")).is_empty() \
			and GameCanvs.state == GameCanvs.State.FIGHT
	if is_instance_valid(_stats_root):
		_stats_root.visible = show
	_stats_layer.visible = show


func _collect_stat_players() -> Array:
	var out: Array = []
	for team_id in [1, 2]:
		if not Game.teams.has(team_id):
			continue
		var team = Game.teams[team_id]
		if team == null or not is_instance_valid(team):
			continue
		for player in team.players:
			if player == null or not is_instance_valid(player):
				continue
			out.append({"team": team_id, "player": player, "index": int(player.index)})
	return out


func _player_display_name(player) -> String:
	var text := str(player.name_text).strip_edges()
	if text.is_empty() and is_instance_valid(ReplayPlayer):
		var st := _name_state("%d:%d" % [int(player.team.id), int(player.index)], int(ReplayPlayer.get("played_count")))
		text = str(st.get("name", "")).strip_edges()
	if text.is_empty():
		text = str(player.player_name).strip_edges()
	if text.is_empty():
		text = "?"
	if text.length() > 10:
		text = text.substr(0, 9) + "…"
	return text


func _make_stat_label(text: String, font_size: int, color: Color, width: float, align: int) -> Label:
	var label := Label.new()
	label.text = text
	label.custom_minimum_size = Vector2(width, 0)
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.horizontal_alignment = align
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _add_stat_row(team_text: String, name_text: String, is_team: bool) -> Array:
	var cells: Array = []
	var team_color := Color(0.82, 0.88, 0.98)
	var name_color := Color(0.95, 0.97, 1.0) if not is_team else Color(0.95, 0.88, 0.6)
	var num_color := Color(1, 1, 1) if not is_team else Color(0.95, 0.88, 0.6)
	_stats_grid.add_child(_make_stat_label(team_text, 14, team_color, 40, HORIZONTAL_ALIGNMENT_LEFT))
	_stats_grid.add_child(_make_stat_label(name_text, 14, name_color, 108, HORIZONTAL_ALIGNMENT_LEFT))
	for i in range(5):
		var label := _make_stat_label("0", 14, num_color, 42, HORIZONTAL_ALIGNMENT_CENTER)
		_stats_grid.add_child(label)
		cells.append(label)
	return cells


func _rebuild_stats_table(entries: Array) -> void:
	if not is_instance_valid(_stats_grid):
		return
	for child in _stats_grid.get_children():
		_stats_grid.remove_child(child)
		child.queue_free()
	_stats_rows.clear()

	var header_colors := Color(0.68, 0.78, 0.92)
	_stats_grid.add_child(_make_stat_label("队伍", 13, header_colors, 40, HORIZONTAL_ALIGNMENT_LEFT))
	_stats_grid.add_child(_make_stat_label("球员", 13, header_colors, 108, HORIZONTAL_ALIGNMENT_LEFT))
	for text in ["扣球", "拦网", "发球", "进攻", "总分"]:
		_stats_grid.add_child(_make_stat_label(text, 13, header_colors, 42, HORIZONTAL_ALIGNMENT_CENTER))

	var team_order: Array = []
	for entry in entries:
		if int(entry["team"]) not in team_order:
			team_order.append(int(entry["team"]))
	for team_id in team_order:
		var team_cells := _add_stat_row("队伍 %d" % int(team_id), "全队", true)
		_stats_rows.append({"kind": "team", "team": team_id, "cells": team_cells})
		for entry in entries:
			if int(entry["team"]) != int(team_id):
				continue
			var player = entry["player"]
			var cells := _add_stat_row("", _player_display_name(player), false)
			_stats_rows.append({
				"kind": "player",
				"team": int(team_id),
				"index": int(entry["index"]),
				"player": player,
				"cells": cells,
			})


func _build_attack_events(path: String) -> void:
	_stats_path = path
	_attack_events.clear()
	var packets = ReplayPlayer.get("_packets")
	if not (packets is Array):
		return
	for i in range(packets.size()):
		var packet = packets[i]
		if not (packet is Dictionary):
			continue
		var d = packet.get("d", {})
		if not (d is Dictionary):
			continue
		var data = d.get("data", {})
		if not (data is Dictionary):
			continue
		var team_data = data.get("team", {})
		if not (team_data is Dictionary):
			continue
		for team_key in team_data:
			var members = team_data[team_key]
			if not (members is Dictionary):
				continue
			for player_key in members:
				var info = members[player_key]
				if not (info is Dictionary):
					continue
				if not info.has("atk"):
					continue
				var atk = info["atk"]
				if not (atk is Dictionary):
					continue
				var atk_type := int(atk.get("type", 0))
				# AtkType: Normal=1, Kill=2；HighPass=3 / HighUnPass=4 是传球取消类，不计进攻
				if atk_type == 3 or atk_type == 4:
					continue
				_attack_events.append({
					"i": i,
					"key": "%d:%d" % [int(team_key), int(player_key)],
				})


func _attack_counts(cursor: int) -> Dictionary:
	var out := {}
	for event in _attack_events:
		if int(event["i"]) >= cursor:
			break
		var key := str(event["key"])
		out[key] = int(out.get(key, 0)) + 1
	return out


func _refresh_stats_ui() -> void:
	if not is_instance_valid(_stats_layer) or not _stats_layer.visible:
		return
	if not is_instance_valid(ReplayPlayer):
		return
	if str(ReplayPlayer.get("path")).is_empty():
		return

	_sync_replay_names()
	if _stats_path != ReplayPlayer.path:
		_stats_path = ReplayPlayer.path
		_attack_events.clear()
		# 大回放不做全量指令扫描：播放开始不卡、少一次内存/CPU 峰值；分数/扣球数仍由游戏状态显示。
		if int(ReplayPlayer.get("packet_count")) <= 60000:
			_build_attack_events(ReplayPlayer.path)

	var entries := _collect_stat_players()
	var signature_parts: Array[String] = []
	for entry in entries:
		var pl = entry["player"]
		signature_parts.append("%d:%d:%s" % [
			int(entry["team"]), int(entry["index"]), _player_display_name(pl)])
	var signature := "|".join(signature_parts)
	if signature != _stats_signature or _stats_rows.is_empty():
		_stats_signature = signature
		_rebuild_stats_table(entries)

	var score1 := 0
	var score2 := 0
	if Game.teams.has(1):
		score1 = int(Game.teams[1].score)
	if Game.teams.has(2):
		score2 = int(Game.teams[2].score)
	if is_instance_valid(_stats_score_label):
		_stats_score_label.text = "%d : %d" % [score1, score2]

	var counts := _attack_counts(int(ReplayPlayer.get("played_count")))
	for row in _stats_rows:
		var cells: Array = row["cells"]
		if str(row["kind"]) == "team":
			var team_id := int(row["team"])
			var sum_shoot := 0
			var sum_block := 0
			var sum_ace := 0
			var sum_attack := 0
			for entry in entries:
				if int(entry["team"]) != team_id:
					continue
				var pl = entry["player"]
				sum_shoot += int(pl.shoot_score)
				sum_block += int(pl.block_score)
				sum_ace += int(pl.ace_score)
				sum_attack += int(counts.get("%d:%d" % [team_id, int(entry["index"])], 0))
			cells[0].text = str(sum_shoot)
			cells[1].text = str(sum_block)
			cells[2].text = str(sum_ace)
			cells[3].text = str(sum_attack)
			cells[4].text = str(sum_shoot + sum_block + sum_ace)
		else:
			var pl = row["player"]
			if pl == null or not is_instance_valid(pl):
				continue
			var shoot := int(pl.shoot_score)
			var block := int(pl.block_score)
			var ace := int(pl.ace_score)
			var attack_count := int(counts.get("%d:%d" % [int(row["team"]), int(row["index"])], 0))
			cells[0].text = str(shoot)
			cells[1].text = str(block)
			cells[2].text = str(ace)
			cells[3].text = str(attack_count)
			cells[4].text = str(shoot + block + ace)
