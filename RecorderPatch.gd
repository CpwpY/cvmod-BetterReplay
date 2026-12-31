extends "res://Game/ReplayRecorder.gd"
## BetterReplay 的录制器补丁：接管自动清理逻辑。
## 读取 user://BetterReplay.json 里的 max_replays、锁定和收藏表，
## 超过上限时从最老的未锁定/未收藏回放开始删，最新一条和锁定/收藏的回放不动。


## 本机是不是“游戏权威”（负责发球/比分/全部球员数据）。
## 注意区分“房间 host”和“游戏权威”：0.71 的服务器托管房（服务器托管/agent）里，
## 玩家 CPY 可以是 Steam 房主（is_room_host=true），但权威是服务器/agent（authority_id 不同）。
## 这种房间如果按“房主就记自己发出的包”来录，只能录到房主自己的 team 包（没有 ball/Game），
## 回放就会整局球悬空、比分不动。
func _br_is_game_authority() -> bool:
	if not is_instance_valid(Game):
		return false
	# 0.5.0（适配 0.73）：在线/房间一律以游戏自己算好的 Game.is_authority 为准。
	# 0.73 托管房里玩家可以是房间 host（is_room_host=true）而权威是服务端/agent
	# （is_authority=false）；current_room_info 未必带 authority_id，不能再按“无该字段
	# 就认为房主是权威”的回退，也不能按 is_room_host 判断。否则会走错分支：
	# _on_send 只录到发给权威的本人 team 包、真正的权威下行被 _on_receive 忽略，
	# 整局无 ball/Game，save 时被判不可播放而丢弃——表现就是“打完了没有回放”。
	# 离线单机 recording 由 ReplayRecorder._begin_recording 置 local_authoritative=true。
	if bool(Game.get("is_in_room")) or bool(Game.get("is_online_game_started")):
		return bool(Game.get("is_authority"))
	return bool(Game.get("is_authority")) or (is_instance_valid(ServerProcessor) and bool(ServerProcessor.get("local_authoritative")))


## 只有本机是游戏权威时，_on_send 录到的广播才包含 ball/Game/全部 team；
## 非权威方（包括托管房的房间 host）发给权威的包只有自己的 team，不能作为整包回放源
## （改由 _on_receive 录权威下发）。权威不再要求 is_room_host=true（0.73 agent 权威可非房主）。
## 但非权威客户端发出的 to_host 包里带有「本人 dig」（0.70.6/0.72.x 的 guest 流程）：
## 不录整包，只提取本人 dig 合成标准 unitInfo 包自录（修复 guest 录制者无 dig）。
func _on_send(_type: String, data: Variant) -> void:
	if not is_instance_valid(Game):
		return
	if _br_is_game_authority():
		_br_bind_local_players()
		_record(data)
		return
	_br_record_own_dig_from_outgoing(data)


## 非权威方（0.73 托管房的房间 host 也一样）收到权威下发的完整 unitInfo；
## 记录它。权威房主自己发出的广播已由 _on_send 记录，忽略回包避免重复。
func _on_receive(data: Variant) -> void:
	if not (data is Dictionary):
		return
	if str(data.get("type", "")) != "unitInfo":
		return
	if is_instance_valid(Game) and _br_is_game_authority():
		return
	_record(data)



## ============================ 本地动作自录（0.2.8） ============================
## 回放只同步“别人”的 dig：自己发出的 dig 由权威/主机转给别人，不会回到自己；
## _on_receive 录不到、_on_send/本地模式也没有自己的 dig（0.70.3 权威分支无 dig）。
## 这里在本地直接监听本人球员的 on_player_dig，合成标准 unitInfo 包写进本地录像；
## 再用 _record 过滤掉同一动作的回显/广播，避免重复。
## 只影响本地录像，不走网络、不影响其他客户端。
const BR_LOCAL_DIG_WINDOW := 8
const BR_LOCAL_DIG_LOG_MAX := 64
var _br_bound_players: Array = []
var _br_local_keys: Dictionary = {}
var _br_capture_keys: Dictionary = {}
var _br_own_dig_log: Array = []
var _br_inject_own := false
var _br_ended := false
var _br_bind_checks := 0


func _ensure_connected() -> void:
	super._ensure_connected()
	if is_instance_valid(Game):
		if not Game.on_start_game.is_connected(_br_on_game_start):
			Game.on_start_game.connect(_br_on_game_start)
		if not Game.game_ended.is_connected(_br_on_game_end):
			Game.game_ended.connect(_br_on_game_end)
		if not Game.on_back_title.is_connected(_br_on_game_end):
			Game.on_back_title.connect(_br_on_game_end)
	_br_bind_local_players()


## 在线开局时 on_start_game 发出时本机真人 Player 节点可能还没建好（start_online_game 在信号之后才 load_new_player）；
## 0.2.8 只在 on_start_game + 一次 deferred 里绑定，导致在线主机/客机经常一个都没绑上（主机无 dig 的根因）。
## 这里每帧轻量重绑/纠正（只检查至多 6 个 Player 节点，已连接则直接跳过），确保新赛季/换人/后创建的本人节点都能接上。
func _process(_delta: float) -> void:
	if _br_ended:
		return
	if not is_instance_valid(Game):
		return
	if not (is_recording or bool(Game.get("is_in_room")) or bool(Game.get("is_game_started"))):
		return
	_br_bind_checks += 1
	# 每 2 帧足够快（首次 dig 前必然已完成）；避免无谓开销
	if (_br_bind_checks & 1) == 0:
		_br_bind_local_players()


func _br_on_game_start() -> void:
	_br_ended = false
	_br_own_dig_log.clear()
	_br_bind_local_players()
	call_deferred("_br_bind_local_players")


func _br_on_game_end() -> void:
	_br_ended = true
	_br_unbind_local_players()


func _br_is_local_human(p) -> bool:
	if p == null or not is_instance_valid(p):
		return false
	var team = p.get("team")
	if team == null:
		return false
	var is_cur := false
	if is_instance_valid(Game):
		var cur = Game.get("cur_player")
		is_cur = cur != null and p == cur
	if not bool(p.get("is_local")) and not is_cur:
		return false
	var st = p.get("state")
	if st != null and int(st) != 1:  # Player.State.Player == 1；AI/空位不接
		return false
	return true


## 0.4.0：权威主机/房主还要接管远端真人球员已被判定的 on_player_dig。
## 非权威端仍只捕获本人；权威端捕获所有 state=Player 的真人槽（离线 AI 不接）。
func _br_is_tracked_human(p) -> bool:
	if _br_is_local_human(p):
		return true
	if p == null or not is_instance_valid(p):
		return false
	if not _br_is_game_authority():
		return false
	if p.get("team") == null:
		return false
	var st = p.get("state")
	return st != null and int(st) == 1


func _br_own_key(p) -> String:
	var team = p.get("team")
	if team == null:
		return ""
	return "%d:%d" % [int(team.id), int(p.get("index"))]


func _br_connect_local_player(p) -> bool:
	if not _br_is_tracked_human(p):
		return false
	if not p.has_signal("on_player_dig"):
		return false
	var key := _br_own_key(p)
	if key == "":
		return false
	_br_capture_keys[key] = true
	if _br_is_local_human(p):
		_br_local_keys[key] = true
	if _br_bound_players.has(p):
		return true
	var cb := Callable(self, "_br_on_local_dig").bind(p)
	if not p.on_player_dig.is_connected(cb):
		p.on_player_dig.connect(cb)
	_br_bound_players.append(p)
	return true


func _br_bind_local_players() -> void:
	if not is_instance_valid(Game):
		return
	var candidates: Array = []
	var players = Game.get("players")
	if players is Array:
		for p in players:
			if p != null and not candidates.has(p):
				candidates.append(p)
	var cur = Game.get("cur_player")
	if cur != null and not candidates.has(cur):
		candidates.append(cur)
	var cur2 = Game.get("cur_player_2p")
	if cur2 != null and not candidates.has(cur2):
		candidates.append(cur2)
	for p in candidates:
		_br_connect_local_player(p)
	# 重建占位表：_br_local_keys 仅本人（客机 to_host 提取用）；
	# _br_capture_keys 是本机权威可确认的全部真人（主机自录/回显过滤用）。
	# 换队/换座位后旧 key 不能继续被当作本人或旧队友。
	var live_local_keys: Dictionary = {}
	var live_capture_keys: Dictionary = {}
	for p in _br_bound_players:
		if p != null and is_instance_valid(p) and _br_is_tracked_human(p):
			var k := _br_own_key(p)
			if k != "":
				live_capture_keys[k] = true
				if _br_is_local_human(p):
					live_local_keys[k] = true
	_br_local_keys = live_local_keys
	_br_capture_keys = live_capture_keys


func _br_unbind_local_players() -> void:
	for p in _br_bound_players:
		if p != null and is_instance_valid(p) and p.has_signal("on_player_dig"):
			var cb := Callable(self, "_br_on_local_dig").bind(p)
			if p.on_player_dig.is_connected(cb):
				p.on_player_dig.disconnect(cb)
	_br_bound_players.clear()
	_br_local_keys.clear()
	_br_capture_keys.clear()
	_br_own_dig_log.clear()


func _br_log_recent_own_dig(key: String, f: int, typ: int, cancel: bool) -> bool:
	var lo := int(f) - BR_LOCAL_DIG_WINDOW
	for i in range(_br_own_dig_log.size() - 1, -1, -1):
		var e = _br_own_dig_log[i]
		if int(e.get("f", -9999)) < lo:
			break
		if str(e.get("key", "")) == key and int(e.get("type", -1)) == typ and bool(e.get("cancel", false)) == cancel:
			return true
	return false


func _br_remember_own_dig(key: String, f: int, typ: int, cancel: bool) -> void:
	_br_own_dig_log.append({"key": key, "f": int(f), "type": typ, "cancel": cancel})
	while _br_own_dig_log.size() > BR_LOCAL_DIG_LOG_MAX:
		_br_own_dig_log.pop_front()


func _br_packet_has_own_dig(key: String, f: int, typ: int, cancel: bool) -> bool:
	if not (key in _br_capture_keys):
		return false
	var parts := key.split(":")
	if parts.size() != 2:
		return false
	var tid := int(parts[0])
	var idx := int(parts[1])
	var lo := int(f) - BR_LOCAL_DIG_WINDOW
	for i in range(_packets.size() - 1, -1, -1):
		var pk = _packets[i]
		if not (pk is Dictionary):
			continue
		if int(pk.get("f", -99999)) < lo:
			break
		var d = pk.get("d", {})
		if not (d is Dictionary):
			continue
		var data = d.get("data", {})
		if not (data is Dictionary):
			continue
		var team = data.get("team", {})
		if not (team is Dictionary):
			continue
		var members = team.get(tid, team.get(str(tid), null))
		if not (members is Dictionary):
			continue
		var info = members.get(idx, members.get(str(idx), null))
		if not (info is Dictionary) or not info.has("dig"):
			continue
		var dd = info["dig"]
		var tv = _br_dig_type_cancel(dd)
		if dd is Dictionary and int(tv[0]) == typ and bool(tv[1]) == cancel:
			return true
	return false


## 角度定向 dig（自定义方向）的出站包只有 angle/len，没有 type/isCancel：
## 权威收到后按 async_dig(type=0, isCancel=false, angle, len) 执行并 emit；
## 去重签名按同一口径归一化，避免角度 dig 的回显漏过滤或不能自录。
func _br_dig_type_cancel(dd) -> Array:
	if not (dd is Dictionary):
		return [-999, false]
	if dd.has("type"):
		return [int(dd.get("type", -1)), bool(dd.get("isCancel", false))]
	if dd.has("angle"):
		return [0, bool(dd.get("isCancel", false))]
	return [-999, bool(dd.get("isCancel", false))]


func _br_on_local_dig(type, is_cancel, angle, length, p = null) -> void:
	if not is_recording or _blocked_recording():
		return
	if p == null or not is_instance_valid(p) or not _br_is_tracked_human(p):
		return
	var key := _br_own_key(p)
	if key == "":
		return
	var typ := int(type)
	var canc := bool(is_cancel)
	var dig_data := {"type": typ, "isCancel": canc}
	if angle is Vector2 and (angle as Vector2).length() > 0.001:
		dig_data["angle"] = [angle.x, angle.y]
		dig_data["len"] = float(length)
	# 权威端收到的是游戏已执行并 emit 的 dig；非权威本地回调没有权威确认。
	_br_inject_own_dig(key, dig_data, _br_is_game_authority())


## 取本人 dig 的权威数据（已绑定本人的 key、未结束对局）：
## 同时服务主机 on_player_dig 回调与客机 to_host 发包提取，两个入口谁先到谁注入，后者被日志/包检查去重。
func _br_inject_own_dig(key: String, dig_data: Dictionary, confirmed: bool = true) -> void:
	if not is_recording or _blocked_recording():
		return
	if not _br_capture_keys.has(key):
		return
	var payload: Dictionary = dig_data.duplicate(true)
	if not payload.has("type") and payload.has("angle"):
		payload["type"] = 0
		if not payload.has("isCancel"):
			payload["isCancel"] = false
	if not payload.has("type"):
		return
	# 非权威端无权威回执，自录只作 provisional；标准回放字段/玩法读取不受影响。
	if not confirmed:
		payload["brUnverified"] = true
	var typ := int(payload.get("type", 0))
	var canc := bool(payload.get("isCancel", false))
	var f := int(Engine.get_physics_frames())
	if _br_log_recent_own_dig(key, f, typ, canc):
		return
	if _br_packet_has_own_dig(key, f, typ, canc):
		return
	var parts := key.split(":")
	var tid := int(parts[0])
	var idx := int(parts[1])
	var packet := {"type": "unitInfo", "data": {"team": {tid: {idx: {"dig": payload}}}}}
	# 先记日志再 _record，后续同动作回显/广播会被 _record 过滤
	_br_remember_own_dig(key, f, typ, canc)
	_br_inject_own = true
	_record(packet)
	_br_inject_own = false


## 非权威客户端（guest / 托管房非权威房主）的 dig 由 dig_rpc → ServerProcessor.sync_now() → _on_send("to_host", data) 发出；
## 线上 guest 的 Game.is_host_handler=false，Player.dig() 可能在 emit on_player_dig 之前就 return（0.70.6/0.72.x）；
## 所以不能只靠 on_player_dig：从本机发出的 team 包里提取本人的 dig，合成标准 unitInfo 包自录。
## 注意：只提取 _br_local_keys 里的本人槽位，不录整包（to_host 包没有 ball/Game，整包录会变坏回放）。
func _br_record_own_dig_from_outgoing(data) -> void:
	if not is_recording or _blocked_recording():
		return
	if not (data is Dictionary):
		return
	var obj = data.get("data", null)
	if not (obj is Dictionary):
		return
	var team = obj.get("team", null)
	if not (team is Dictionary):
		return
	for tid in team:
		var members = team[tid]
		if not (members is Dictionary):
			continue
		for idx in members:
			var key := "%d:%d" % [int(tid), int(idx)]
			if not _br_local_keys.has(key):
				continue
			var info = members[idx]
			if not (info is Dictionary) or not info.has("dig"):
				continue
			var raw = info["dig"]
			if not (raw is Dictionary):
				continue
			var dig_data: Dictionary = raw.duplicate(true)
			if not dig_data.has("type") and dig_data.has("angle"):
				dig_data["type"] = 0
				dig_data["isCancel"] = false
			if int(dig_data.get("type", -1)) < 0:
				continue
			# 客机/非权威发出即自录，没有权威接受回执：标 brUnverified。
			_br_inject_own_dig(key, dig_data, false)


## 过滤掉“已本地自录”的本人 dig 回显/广播；保留同包里其他字段（ball/Game/别人/其他球员）。
func _br_filter_duplicate_own_dig(data):
	if not (data is Dictionary):
		return data
	var obj = data.get("data", null)
	if not (obj is Dictionary):
		return data
	var team = obj.get("team", null)
	if not (team is Dictionary) or team.is_empty():
		return data
	var now := int(Engine.get_physics_frames())
	var hit := false
	for tid in team:
		var members = team[tid]
		if not (members is Dictionary):
			continue
		for idx in members:
			var info = members[idx]
			if not (info is Dictionary) or not info.has("dig"):
				continue
			var key := "%d:%d" % [int(tid), int(idx)]
			if not _br_capture_keys.has(key):
				continue
			var dd = info["dig"]
			if not (dd is Dictionary):
				continue
			var tv = _br_dig_type_cancel(dd)
			if _br_log_recent_own_dig(key, now, int(tv[0]), bool(tv[1])):
				hit = true
				break
		if hit:
			break
	if not hit:
		return data
	var copy: Dictionary = (data as Dictionary).duplicate(true)
	var cdata = copy.get("data", {})
	var cteam = cdata.get("team", {}) if cdata is Dictionary else {}
	if cteam is Dictionary:
		for tid in cteam.keys():
			var cid := int(tid)
			var cm = cteam[tid]
			if not (cm is Dictionary):
				continue
			for idx in cm.keys():
				var key2 := "%d:%d" % [cid, int(idx)]
				if not _br_capture_keys.has(key2):
					continue
				var cinfo = cm[idx]
				if not (cinfo is Dictionary) or not cinfo.has("dig"):
					continue
				var cdd = cinfo["dig"]
				var tv2 = _br_dig_type_cancel(cdd)
				if cdd is Dictionary and _br_log_recent_own_dig(key2, now, int(tv2[0]), bool(tv2[1])):
					cinfo.erase("dig")
					if cinfo.is_empty():
						cm.erase(idx)
			if cm.is_empty():
				cteam.erase(tid)
		if cteam.is_empty():
			cdata.erase("team")
	if cdata is Dictionary and cdata.is_empty():
		return null
	return copy


## 所有录制来源（_on_send / _on_receive / 本地 _physics_process）最终都走 _record；
## 在注入期间放行，其余时候把重复的本人 dig 过滤掉。
func _record(data: Variant) -> void:
	if not _br_inject_own:
		if not _br_ended and is_instance_valid(Game):
			_br_bind_local_players()
		data = _br_filter_duplicate_own_dig(data)
		if data == null:
			return
	super._record(data)


const BR_CONFIG_PATH := "user://BetterReplay.json"
const TRAIN_FILE_PREFIX := "replay_train_"


## 回放保真（0.5.2 / 游戏 0.73.2）：meta 里额外写入录制时的对局设置。
## 0.73.2 新增 no_parry_zone_percent（禁区内不可弹反）；游戏自带回放 meta 不存
## match_settings，回放时若沿用当前大厅设置会把禁区/界线/球网等恢复错。
func _br_match_settings_snapshot() -> Dictionary:
	if not is_instance_valid(Game):
		return {}
	var ms = Game.get("match_settings")
	if ms == null:
		return {}
	if ms.has_method("to_dict"):
		var d = ms.call("to_dict")
		if d is Dictionary:
			return (d as Dictionary).duplicate(true)
	elif ms is Dictionary:
		return (ms as Dictionary).duplicate(true)
	return {}


func _build_meta() -> Dictionary:
	var meta: Dictionary = super._build_meta()
	var settings := _br_match_settings_snapshot()
	if not settings.is_empty():
		meta["match_settings"] = settings
	return meta


func _br_capture_match_settings() -> void:
	if not (_meta is Dictionary) or (_meta as Dictionary).is_empty():
		return
	var settings := _br_match_settings_snapshot()
	if not settings.is_empty():
		(_meta as Dictionary)["match_settings"] = settings


func _save(file_name: String, allow_empty: bool) -> void:
	_br_capture_match_settings()
	super._save(file_name, allow_empty)


func _is_training_session() -> bool:
	var lm = get_node_or_null("/root/LevelManager")
	return lm != null and str(lm.get("state")) == "Train"


## 训练录像单独命名/标注：replay_train_YYYYMMDD_HHMMSS.bin + 标题“训练录像｜…”，
## 与对局录像 replay_YYYYMMDD_HHMMSS.bin 区分开；列表/导出/收藏都按 replay_ 前缀兼容。
func save(file_name: String = "") -> void:
	if not _br_inject_own:
		_br_own_dig_log.clear()
	_br_capture_match_settings()
	if file_name.is_empty() and _is_training_session():
		var stamp: String = Time.get_datetime_string_from_system()
		var clean: String = stamp.replace(":", "").replace("-", "").replace("T", "_")
		var train_name: String = TRAIN_FILE_PREFIX + clean + ".bin"
		super.save(train_name)
		var train_path: String = dir_path.path_join(train_name)
		if FileAccess.file_exists(train_path) and has_method("set_replay_title"):
			var shown: String = Time.get_datetime_string_from_system().replace("T", " ")
			set_replay_title(train_path, "训练录像｜弹反训练（BetterTraining）｜" + shown)
		_free_recorder_buffers()
		return
	super.save(file_name)
	_br_own_dig_log.clear()
	_free_recorder_buffers()


func _free_recorder_buffers() -> void:
	# 原版 save() 写完后仍把整份 _packets 留在内存；录完立刻播大回放时会双份占内存。
	_packets = []
	_meta = {}
	recorded_count = 0


func _prune_old_files() -> void:
	var max_replays := 20
	var locked := {}
	if FileAccess.file_exists(BR_CONFIG_PATH):
		var file := FileAccess.open(BR_CONFIG_PATH, FileAccess.READ)
		if file != null:
			var parsed = JSON.parse_string(file.get_as_text())
			file.close()
			if parsed is Dictionary:
				max_replays = clampi(int(parsed.get("max_replays", 20)), 1, 999)
				var items = parsed.get("items", {})
				if items is Dictionary:
					for key in items:
						var item = items[key]
						if item is Dictionary and (bool(item.get("locked", false)) or bool(item.get("favorite", false))):
							# 收藏即保护：即使配置里 locked 暂时没写入，也先按锁定对待。
							locked[str(key)] = true

	# _collect_files()：按修改时间从新到旧排列的 [mtime, path] 数组
	var entries := _collect_files()
	var total := entries.size()
	if total <= max_replays:
		return

	# 从最老的开始删；保留最新一条（entries[0]），锁定的跳过
	for i in range(entries.size() - 1, 0, -1):
		if total <= max_replays:
			break
		var full_path := str(entries[i][1])
		var file_name := full_path.get_file()
		if bool(locked.get(file_name, false)):
			continue
		if DirAccess.remove_absolute(full_path) == OK:
			total -= 1
			var title_path := full_path + ".title"
			if FileAccess.file_exists(title_path):
				DirAccess.remove_absolute(title_path)
			var skills_path := full_path + ".skills.json"
			if FileAccess.file_exists(skills_path):
				DirAccess.remove_absolute(skills_path)
