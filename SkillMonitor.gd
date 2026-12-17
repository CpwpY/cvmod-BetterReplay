extends Node
## BetterReplay 隐藏技巧数据采集器。
## 不显示任何 UI；仅在录制回放时把目标技巧需要、但原版回放没有直接接口的事件
## 写到回放旁边的 .skills.json 侧车文件，供离线分析使用。
## 侧车文件不参与回放播放，真人玩家不需要看。

const TAG := "[BRSkills]"
const SCHEMA := "bt_skills"
const VERSION := 1

var _active := false
var _events: Array = []
var _players_meta: Array = []
var _connections: Array = []
var _connected_players := {}
var _ball_connected := false
var _start_frame := 0
var _prev_ball: Dictionary = {}
var _prev_disable := false
var _prev_is_service := false
var _last_action := {}
var _last_touch_event := {}
var _last_dash_frame := {}
var _last_jump_frame := {}
var _last_block_state := {}
var _pending_after: Array = []
var _stop_frames := 0
var _saved_once := false


func _physics_process(_delta: float) -> void:
	var rec = get_node_or_null("/root/ReplayRecorder")
	if rec == null:
		return
	var recording := bool(rec.get("is_recording"))
	if not _active:
		if recording:
			_start_session()
		return
	if recording:
		_stop_frames = 0
		_tick()
	else:
		_stop_frames += 1
		if _stop_frames > 120:
			var p := ""
			if rec.has_method("get_latest_path"):
				p = str(rec.call("get_latest_path"))
			finalize(p)


func _start_session() -> void:
	_active = true
	_events.clear()
	_players_meta.clear()
	_connections.clear()
	_connected_players.clear()
	_ball_connected = false
	_prev_ball = {}
	_prev_disable = false
	_prev_is_service = false
	_last_action.clear()
	_last_touch_event.clear()
	_last_dash_frame.clear()
	_last_jump_frame.clear()
	_last_block_state.clear()
	_pending_after.clear()
	_stop_frames = 0
	_saved_once = false
	_start_frame = Engine.get_physics_frames()
	_connect_world()
	print(TAG, " session start f=", _start_frame)


func _connect_world() -> void:
	var players := _all_players()
	for p in players:
		_connect_player(p)
	var ball = RoundManager.ball
	if ball != null and is_instance_valid(ball) and not _ball_connected:
		_connect_callable(ball.on_atker_change, _on_atker_change)
		_connect_callable(ball.on_collide, _on_collide)
		_connect_callable(ball.on_hit_times_change, _on_hit_times_change)
		_connect_callable(ball.on_ball_falled, _on_ball_falled)
		_connect_callable(ball.on_new_team_area, _on_new_team_area)
		_connect_callable(ball.on_disable_changed, _on_disable_changed)
		_ball_connected = true


func _connect_callable(sig: Signal, callable: Callable) -> void:
	if not sig.is_connected(callable):
		sig.connect(callable)
		_connections.append([sig, callable])


func _connect_player(p) -> void:
	if p == null or not is_instance_valid(p):
		return
	if _connected_players.has(p):
		return
	_connected_players[p] = true
	var role := str(p.player_name)
	var team_id := int(p.team.id) if p.team != null else 0
	var idx := int(p.index)
	_players_meta.append({"team": team_id, "idx": idx, "name": role, "node": str(p.name)})
	_connect_callable(p.on_player_atk, _on_player_atk.bind(p))
	_connect_callable(p.on_player_dig, _on_player_dig.bind(p))
	_connect_callable(p.on_player_defend, _on_player_defend.bind(p))
	_connect_callable(p.on_player_dash, _on_player_dash.bind(p))
	_connect_callable(p.on_player_jump, _on_player_jump.bind(p))
	_connect_callable(p.on_dig_defend, _on_dig_defend.bind(p))
	_connect_callable(p.on_defended, _on_defended.bind(p))
	_connect_callable(p.on_second_ball, _on_second_ball.bind(p))
	_connect_callable(p.on_atk_heavy, _on_atk_heavy.bind(p))
	_connect_callable(p.on_atk_soft, _on_atk_soft.bind(p))
	_connect_callable(p.on_atk_over, _on_atk_over.bind(p))


func _all_players() -> Array:
	var arr: Array = []
	for p in Game.players:
		if p != null and is_instance_valid(p):
			arr.append(p)
	return arr


func _ball_snapshot() -> Dictionary:
	var b = RoundManager.ball
	if b == null or not is_instance_valid(b):
		return {}
	var out := {
		"x": _r(b.global_position.x),
		"y": _r(b.global_position.y),
		"vx": _r(b.velocity.x),
		"vy": _r(b.velocity.y),
		"spd": _r(b.velocity.length()),
		"hit": int(b.hit_times),
		"service": 1 if bool(b.is_service) else 0,
		"disable": 1 if bool(b.disable) else 0,
		"falled": 1 if bool(b.is_falled) else 0,
	}
	if b.atker != null and is_instance_valid(b.atker):
		out["atk"] = [int(b.atker.team.id), int(b.atker.index)]
	if b.shooter != null and is_instance_valid(b.shooter):
		out["sht"] = [int(b.shooter.team.id), int(b.shooter.index)]
	if b.servicer != null and is_instance_valid(b.servicer):
		out["srv"] = [int(b.servicer.team.id), int(b.servicer.index)]
	return out


func _players_snapshot() -> Array:
	var arr: Array = []
	for p in _all_players():
		var blk := bool(p.get("block_state")) if p.get("block_state") != null else false
		var jp := bool(p.get("jump_press")) if p.get("jump_press") != null else false
		arr.append({
			"t": int(p.team.id) if p.team != null else 0,
			"i": int(p.index),
			"n": str(p.player_name),
			"x": _r(p.global_position.x),
			"y": _r(p.global_position.y),
			"vx": _r(p.velocity.x),
			"vy": _r(p.velocity.y),
			"def": 1 if bool(p.is_defend) else 0,
			"hit": 1 if bool(p.is_hit) else 0,
			"air": 0 if p.is_on_floor() else 1,
			"blk": 1 if blk else 0,
			"jp": 1 if jp else 0,
		})
	return arr


func _r(v: float) -> float:
	return snappedf(float(v), 0.1)


func _log(ev: String, p = null, extra: Dictionary = {}, with_players: bool = false) -> void:
	var e := {"f": Engine.get_physics_frames(), "ev": ev}
	if p != null and is_instance_valid(p):
		e["t"] = int(p.team.id) if p.team != null else 0
		e["i"] = int(p.index)
		e["n"] = str(p.player_name)
	for k in extra:
		e[k] = extra[k]
	e["b"] = _ball_snapshot()
	if with_players:
		e["p"] = _players_snapshot()
	_events.append(e)


func _tick() -> void:
	_connect_world()
	var frame := Engine.get_physics_frames()
	# 下一帧补记“触球后的球速/方向”，用于传球/背传/挑球/假动作的分类。
	if not _pending_after.is_empty():
		var b := _ball_snapshot()
		for e in _pending_after:
			e["after"] = b
		_pending_after.clear()
	var b = RoundManager.ball
	if b != null and is_instance_valid(b):
		var dis := bool(b.disable)
		var srv := bool(b.is_service)
		if _prev_disable and not dis:
			_log("serve_toss", null, {"ball": _ball_snapshot()}, true)
		if not _prev_is_service and srv:
			_log("serve_start", null, {}, false)
		_prev_disable = dis
		_prev_is_service = srv
	# 拦网状态（block_state）变化、球员登场
	for p in _all_players():
		_connect_player(p)
		if _connected_players.has(p):
			var blk := bool(p.get("block_state")) if p.get("block_state") != null else false
			var prev = _last_block_state.get(p, false)
			if blk != prev:
				_last_block_state[p] = blk
				_log("block_state", p, {"on": 1 if blk else 0}, true)
	_prev_ball = _ball_snapshot()


func _mark_action(p, kind: String, typ: int, parry: bool = false) -> void:
	_last_action[p] = {"f": Engine.get_physics_frames(), "kind": kind, "type": typ, "parry": parry}


func _on_player_atk(type, is_custom, angle, length, p) -> void:
	var frame := Engine.get_physics_frames()
	var prev := _prev_ball
	var parry := false
	var in_speed := 0.0
	if not prev.is_empty():
		in_speed = float(prev.get("spd", 0.0))
		var sht = prev.get("sht", [])
		if sht is Array and sht.size() >= 2 and int(sht[0]) != int(p.team.id) and in_speed > 2000.0:
			parry = true
	var last_dash := int(_last_dash_frame.get(p, -9999))
	var press_dash := frame - last_dash <= 4
	var extra := {
		"type": int(type),
		"type_name": _atk_name(int(type)),
		"custom": 1 if bool(is_custom) else 0,
		"angle": [_r(angle.x), _r(angle.y)],
		"length": _r(length),
		"parry_input": 1 if parry else 0,
		"in_speed": _r(in_speed),
		"hit_before": int(prev.get("hit", 0)) if not prev.is_empty() else 0,
		"service_hit": int(prev.get("service", 0)) if not prev.is_empty() else 0,
		"press_dash": 1 if press_dash else 0,
		"dash_age": frame - last_dash,
		"air": 0 if p.is_on_floor() else 1,
	}
	_mark_action(p, "atk", int(type), parry)
	_tag_touch(p, "atk", int(type), parry)
	_log("atk", p, extra, true)
	_pending_after.append(_events[_events.size() - 1])


func _on_player_dig(type, is_cancel, angle, length, p) -> void:
	var extra := {
		"dig_type": int(type),
		"dig_name": _dig_name(int(type)),
		"cancel": 1 if bool(is_cancel) else 0,
		"angle": [_r(angle.x), _r(angle.y)],
		"length": _r(length),
		"air": 0 if p.is_on_floor() else 1,
		"hit_before": int(_prev_ball.get("hit", 0)) if not _prev_ball.is_empty() else 0,
	}
	_mark_action(p, "dig", int(type), false)
	_tag_touch(p, "dig", int(type), false)
	_log("dig", p, extra, true)
	_pending_after.append(_events[_events.size() - 1])


func _on_player_defend(on, p) -> void:
	_log("defend", p, {"on": 1 if bool(on) else 0}, false)


func _on_player_dash(dir, p) -> void:
	_last_dash_frame[p] = Engine.get_physics_frames()
	_log("dash", p, {"dir": [_r(dir.x), _r(dir.y)]}, false)


func _on_player_jump(value, p) -> void:
	_last_jump_frame[p] = Engine.get_physics_frames()
	_log("jump", p, {"value": _r(float(value))}, false)


func _on_dig_defend(p) -> void:
	_log("dig_defend", p, {}, false)


func _on_defended(p) -> void:
	_log("defended", p, {}, false)


func _on_second_ball(p) -> void:
	_log("second_ball", p, {}, false)


func _on_atk_heavy(p) -> void:
	_log("atk_heavy", p, {}, false)


func _on_atk_soft(p) -> void:
	_log("atk_soft", p, {}, false)


func _on_atk_over(on, p) -> void:
	_log("atk_over", p, {"on": 1 if bool(on) else 0}, false)


func _on_atker_change(player) -> void:
	var extra := {"hit": int(RoundManager.ball.hit_times) if RoundManager.ball != null else 0}
	if player != null and is_instance_valid(player):
		var act = _last_action.get(player, {})
		var mode := "other"
		if not act.is_empty() and Engine.get_physics_frames() - int(act.get("f", -9999)) <= 3:
			mode = str(act.get("kind", "other"))
		elif bool(player.is_defend):
			mode = "passive"
		extra["mode"] = mode
		extra["mode_type"] = int(act.get("type", -1)) if not act.is_empty() else -1
		extra["mode_parry"] = 1 if bool(act.get("parry", false)) else 0
		_log("touch", player, extra, true)
		_last_touch_event[player] = _events[_events.size() - 1]
	else:
		_log("touch_none", null, extra, false)


func _tag_touch(p, kind: String, typ: int, parry: bool) -> void:
	# on_atker_change 往往比 on_player_atk/dig 早一帧触发；动作信号到了再回填触球分类。
	var e = _last_touch_event.get(p)
	if e is Dictionary:
		var f := int(e.get("f", -9999))
		if Engine.get_physics_frames() - f <= 3:
			e["mode"] = kind
			e["mode_type"] = typ
			e["mode_parry"] = 1 if parry else 0


func _on_collide(player) -> void:
	if player != null and is_instance_valid(player):
		_log("collide", player, {}, false)
	else:
		_log("collide_world", null, {}, false)


func _on_hit_times_change(value) -> void:
	_log("hit_times", null, {"value": int(value)}, false)


func _on_ball_falled(team) -> void:
	var tid := int(team.id) if team != null else 0
	_log("fall", null, {"team": tid}, true)


func _on_new_team_area() -> void:
	_log("new_area", null, {}, false)


func _on_disable_changed() -> void:
	var b = RoundManager.ball
	if b != null:
		_log("disable", null, {"value": 1 if bool(b.disable) else 0}, false)


func _atk_name(t: int) -> String:
	match t:
		1: return "Normal"
		2: return "Kill"
		3: return "HighPass"
		4: return "HighUnPass"
		_: return "Null"


func _dig_name(t: int) -> String:
	match t:
		0: return "Defend"
		1: return "Atk"
		2: return "PassBall"
		3: return "DropBall"
		_: return "Unknown"


func _disconnect_all() -> void:
	for pair in _connections:
		var sig: Signal = pair[0]
		var cb: Callable = pair[1]
		if sig.is_connected(cb):
			sig.disconnect(cb)
	_connections.clear()
	_connected_players.clear()
	_ball_connected = false


func finalize(replay_path: String) -> void:
	if not _active and _events.is_empty():
		return
	_disconnect_all()
	var out_path := ""
	if not replay_path.is_empty():
		out_path = replay_path + ".skills.json"
		var doc := {
			"v": VERSION,
			"schema": SCHEMA,
			"replay": replay_path,
			"game_version": str(Game.get("version")) if Game.get("version") != null else "",
			"recorded_at": Time.get_datetime_string_from_system(),
			"start_frame": _start_frame,
			"end_frame": Engine.get_physics_frames(),
			"players": _players_meta,
			"events": _events,
		}
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		if f != null:
			f.store_string(JSON.stringify(doc))
			f.close()
			print(TAG, " saved ", out_path, " events=", _events.size())
		else:
			push_warning(TAG + " 写入失败: " + out_path)
	_active = false
	_events.clear()
	_players_meta.clear()
	_prev_ball = {}
	_pending_after.clear()


func _exit_tree() -> void:
	_disconnect_all()
