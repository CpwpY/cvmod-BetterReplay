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
	# 在线房间以 is_authority / authority_id 为准；local_authoritative 可能残留（离线/本地模式用过），
	# 在线时不能拿它判断。
	if bool(Game.get("is_in_room")) or bool(Game.get("is_online_game_started")):
		if bool(Game.get("is_authority")):
			return true
		var info = Game.get("current_room_info")
		if info is Dictionary and info.has("authority_id"):
			return int(info["authority_id"]) == int(Game.peer_id)
		# 没有 authority_id 字段的旧协议（普通 Steam/LAN 房主）：房间 host 就是权威
		return bool(Game.get("is_room_host"))
	if bool(Game.get("is_authority")):
		return true
	return is_instance_valid(ServerProcessor) and bool(ServerProcessor.get("local_authoritative"))


## 只有本机是游戏权威时，_on_send 录到的广播才包含 ball/Game/全部 team；
## 非权威房主/客户端发给权威的包只有自己的 team，不能作为回放源（改由 _on_receive 录权威下发）。
func _on_send(_type: String, data: Variant) -> void:
	if not is_instance_valid(Game) or not Game.is_room_host:
		return
	if not _br_is_game_authority():
		return
	_record(data)


## 非权威房主（服务器托管房）会和普通 guest 一样收到权威下发的完整 unitInfo；
## 记录它。权威房主自己发出的广播已由 _on_send 记录，忽略回包避免重复。
func _on_receive(data: Variant) -> void:
	if not (data is Dictionary):
		return
	if str(data.get("type", "")) != "unitInfo":
		return
	if is_instance_valid(Game) and Game.is_room_host and _br_is_game_authority():
		return
	_record(data)


const BR_CONFIG_PATH := "user://BetterReplay.json"
const TRAIN_FILE_PREFIX := "replay_train_"


func _is_training_session() -> bool:
	var lm = get_node_or_null("/root/LevelManager")
	return lm != null and str(lm.get("state")) == "Train"


## 训练录像单独命名/标注：replay_train_YYYYMMDD_HHMMSS.bin + 标题“训练录像｜…”，
## 与对局录像 replay_YYYYMMDD_HHMMSS.bin 区分开；列表/导出/收藏都按 replay_ 前缀兼容。
func save(file_name: String = "") -> void:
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
