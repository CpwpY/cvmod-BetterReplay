extends "res://Game/ReplayRecorder.gd"
## BetterReplay 的录制器补丁：接管自动清理逻辑。
## 读取 user://BetterReplay.json 里的 max_replays、锁定和收藏表，
## 超过上限时从最老的未锁定/未收藏回放开始删，最新一条和锁定/收藏的回放不动。

const BR_CONFIG_PATH := "user://BetterReplay.json"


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
