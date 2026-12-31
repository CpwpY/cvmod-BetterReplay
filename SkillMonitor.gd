extends Node
## BetterReplay 隐藏技巧数据采集器（0.2.3）。
## 不显示任何 UI；录制回放时把目标技巧需要、但原版回放没有直接接口的事件/标签
## 写到回放旁边的 .skills.json 侧车，供离线分析使用。

const TAG := "[BRSkills]"
const SCHEMA := "bt_skills"
const VERSION := 2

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
var _last_touch_rec := {}
var _touch_history: Array = []
var _last_dash_frame := {}
var _last_jump_frame := {}
var _last_block_state := {}
var _last_block := {}
var _last_attack := {}
var _last_serve_toss := {}
var _last_serve_jump := {}
var _serve_active := false
var _pending_after: Array = []
var _stop_frames := 0
var _raw_actions: Array = []
var _raw_results: Array = []
var _raw_seen: Dictionary = {}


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
	_last_touch_rec.clear()
	_touch_history.clear()
	_last_dash_frame.clear()
	_last_jump_frame.clear()
	_last_block_state.clear()
	_last_block = {}
	_last_attack = {}
	_last_serve_toss = {}
	_last_serve_jump = {}
	_serve_active = false
	_pending_after.clear()
	_stop_frames = 0
	_start_frame = Engine.get_physics_frames()
	_connect_world()
	_connect_network()
	print(TAG, " session start f=", _start_frame)


func _role_of(p) -> String:
	if p == null or not is_instance_valid(p):
		return ""
	match int(p.index):
		1: return "SecondAtker"
		2: return "SubAtker"
		3: return "MainAtker"
	return "P%d" % int(p.index)


func _connect_world() -> void:
	for p in _all_players():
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


## 0.4.0：网络原始动作旁路。Player 动作 signal 只在权威端/部分本地输入链路上发；
## 客机本人攻击/垫球通常在本地被抑制、权威广播也不一定回到本人。
## 这里只读观察收发 unitInfo 里的原始 atk/dig/perfectBlock 字段，不改包、不发包。
func _connect_network() -> void:
	if not is_instance_valid(ServerProcessor):
		return
	_connect_callable(ServerProcessor.send_reliable_data, _on_net_send)
	_connect_callable(ServerProcessor.send_unreliable_data, _on_net_send)
	_connect_callable(ServerProcessor.message_receive, _on_net_receive)


func _on_net_send(_type: String, data: Variant) -> void:
	_tap_unit_info(data, "out")


func _on_net_receive(data: Variant) -> void:
	_tap_unit_info(data, "in")


func _slot_name(team_id: int, idx: int) -> String:
	for p in _all_players():
		if p.team != null and int(p.team.id) == team_id and int(p.index) == idx:
			var shown := str(p.get("name_text")).strip_edges()
			if not shown.is_empty():
				return shown
			return str(p.get("player_name"))
	return ""


func _raw_seen_key(frame: int, tid: int, idx: int, kind: String, value: Variant) -> String:
	return "%d|%d:%d|%s|%s" % [frame, tid, idx, kind, JSON.stringify(value)]


func _raw_clean(value: Variant) -> Variant:
	if value is Vector2:
		var v: Vector2 = value
		return [_r(v.x), _r(v.y)]
	if value is Dictionary:
		var out := {}
		for k in value:
			out[str(k)] = _raw_clean(value[k])
		return out
	if value is Array:
		var arr: Array = []
		for x in value:
			arr.append(_raw_clean(x))
		return arr
	return value


func _tap_unit_info(data: Variant, direction: String) -> void:
	if not _active or not (data is Dictionary):
		return
	if str(data.get("type", "")) != "unitInfo":
		return
	var obj = data.get("data", null)
	if not (obj is Dictionary):
		return
	var team = obj.get("team", null)
	if not (team is Dictionary):
		return
	var frame := int(Engine.get_physics_frames())
	for tid in team:
		var members = team[tid]
		if not (members is Dictionary):
			continue
		var team_id := int(tid)
		for idx in members:
			var info = members[idx]
			if not (info is Dictionary):
				continue
			var slot_idx := int(idx)
			var shown := str(info.get("name", "")) if info.has("name") else _slot_name(team_id, slot_idx)
			for kind in ["atk", "dig"]:
				if not info.has(kind):
					continue
				var raw = info[kind]
				var seen_key := _raw_seen_key(frame, team_id, slot_idx, kind, raw)
				if _raw_seen.has(seen_key):
					continue
				_raw_seen[seen_key] = true
				var clean = _raw_clean(raw.duplicate(true) if raw is Dictionary else raw)
				var entry := {
					"f": frame, "dir": direction, "team": team_id, "idx": slot_idx,
					"name": shown, "kind": kind, "raw": clean,
				}
				if raw is Dictionary:
					entry["type_present"] = raw.has("type")
					entry["angle_present"] = raw.has("angle")
					if raw.has("type"):
						entry["raw_type"] = int(raw["type"])
					if raw.has("angle"):
						var ang = _raw_clean(raw["angle"])
						entry["raw_angle"] = ang.duplicate(true) if ang is Array else ang
					if raw.has("isCancel"):
						entry["raw_is_cancel"] = bool(raw["isCancel"])
					if raw.has("len"):
						entry["raw_len"] = float(raw["len"])
					if not raw.has("type") and raw.has("angle"):
						entry["type_unavailable"] = true
						entry["type_unavailable_reason"] = "angle_only_payload"
						entry["custom_angle_only"] = true
						entry["type_label"] = "CustomAngle"
						entry["label_basis"] = "derived_from_angle_only_payload_not_original_type"
						if kind == "dig":
							entry["authority_normalized_type"] = 0
							entry["authority_normalized_cancel"] = false
					elif raw.has("type"):
						entry["type_label"] = _atk_name(int(raw["type"])) if kind == "atk" else _dig_name(int(raw["type"]))
						entry["label_basis"] = "raw_type"
				_raw_actions.append(entry)
			if info.has("perfectBlock"):
				var pb_val := int(info["perfectBlock"])
				var pb_key := _raw_seen_key(frame, team_id, slot_idx, "perfectBlock", pb_val)
				if not _raw_seen.has(pb_key):
					_raw_seen[pb_key] = true
					_raw_results.append({
						"f": frame, "dir": direction, "team": team_id, "idx": slot_idx,
						"name": shown, "kind": "perfectBlock", "value": pb_val,
						"success": pb_val > 0,
					})
			if info.has("perfectBlockRequest"):
				var req_val := bool(info["perfectBlockRequest"])
				var req_key := _raw_seen_key(frame, team_id, slot_idx, "perfectBlockRequest", req_val)
				if not _raw_seen.has(req_key):
					_raw_seen[req_key] = true
					_raw_results.append({
						"f": frame, "dir": direction, "team": team_id, "idx": slot_idx,
						"name": shown, "kind": "perfectBlockRequest", "value": req_val,
					})


func _connect_player(p) -> void:
	if p == null or not is_instance_valid(p):
		return
	if _connected_players.has(p):
		return
	_connected_players[p] = true
	_players_meta.append({
		"team": int(p.team.id) if p.team != null else 0,
		"idx": int(p.index),
		"role": _role_of(p),
		"name": str(p.player_name),
		"node": str(p.name),
	})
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
		"in": 1 if bool(b.is_in) else 0,
		"block": 1 if bool(b.is_block) else 0,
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
			"r": _role_of(p),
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


func _target_snapshot() -> Array:
	var b = RoundManager.ball
	if b == null or not is_instance_valid(b):
		return []
	var tp = b.get("target_position")
	if tp == null or not is_instance_valid(tp):
		return []
	return [_r(tp.global_position.x), _r(tp.global_position.y)]


func _nearest_role_to_target(team_id: int, target: Array) -> String:
	if target.is_empty():
		return ""
	var tx := float(target[0])
	var best := ""
	var best_d := 1e12
	for q in _all_players():
		if int(q.team.id) != team_id:
			continue
		var d: float = abs(float(q.global_position.x) - tx)
		if d < best_d:
			best_d = d
			best = _role_of(q)
	return best


func _r(v: float) -> float:
	return snappedf(float(v), 0.1)


func _log(ev: String, p = null, extra: Dictionary = {}, with_players: bool = false) -> void:
	var e := {"f": Engine.get_physics_frames(), "ev": ev}
	if p != null and is_instance_valid(p):
		e["t"] = int(p.team.id) if p.team != null else 0
		e["i"] = int(p.index)
		e["r"] = _role_of(p)
		e["n"] = str(p.player_name)
	for k in extra:
		e[k] = extra[k]
	e["b"] = _ball_snapshot()
	if with_players:
		e["p"] = _players_snapshot()
	_events.append(e)


func _touch_prev_n(frame: int, n: int) -> Dictionary:
	var found := 0
	for i in range(_touch_history.size() - 1, -1, -1):
		var t: Dictionary = _touch_history[i]
		if int(t.get("f", 0)) < frame:
			found += 1
			if found >= n:
				return t
	return {}


func _push_touch(p, kind: String, action_type: int, mode: String, parry: bool = false, air: int = -1) -> Dictionary:
	var frame := Engine.get_physics_frames()
	if air < 0:
		air = 0 if p.is_on_floor() else 1
	var rec := {
		"f": frame, "team": int(p.team.id) if p.team != null else 0,
		"idx": int(p.index), "role": _role_of(p), "kind": kind,
		"type": action_type, "mode": mode, "parry": parry, "air": air,
	}
	_touch_history.append(rec)
	while _touch_history.size() > 12:
		_touch_history.pop_front()
	_last_touch_rec[p] = rec
	return rec


func _team_jump_lead(exclude_p) -> Dictionary:
	var out := {}
	var frame := Engine.get_physics_frames()
	var team_id := int(exclude_p.team.id) if exclude_p != null else 0
	for q in _all_players():
		if int(q.team.id) != team_id or q == exclude_p:
			continue
		var lf := int(_last_jump_frame.get(q, -9999))
		if lf > 0 and frame - lf <= 240:
			out[_role_of(q)] = frame - lf
	return out


func _tick() -> void:
	_connect_world()
	var frame := Engine.get_physics_frames()
	if not _pending_after.is_empty():
		var s := _ball_snapshot()
		var tg := _target_snapshot()
		s["target"] = tg
		for e in _pending_after:
			var ee: Dictionary = e
			var team_id := int(ee.get("t", 0))
			s["target_nearest"] = _nearest_role_to_target(team_id, tg)
			ee["after"] = s.duplicate(true)
		_pending_after.clear()
	var b = RoundManager.ball
	if b != null and is_instance_valid(b):
		var dis := bool(b.disable)
		var srv_flag := bool(b.is_service)
		if _prev_disable and not dis:
			_serve_active = true
			_touch_history.clear()
			_last_touch_rec.clear()
			var servicer = b.servicer
			var tp := {"f": frame, "pos": [_r(b.global_position.x), _r(b.global_position.y)]}
			if servicer != null and is_instance_valid(servicer):
				tp["team"] = int(servicer.team.id) if servicer.team != null else 0
				tp["idx"] = int(servicer.index)
				tp["role"] = _role_of(servicer)
				tp["player_pos"] = [_r(servicer.global_position.x), _r(servicer.global_position.y)]
				_log("serve_toss", servicer, {"toss_pos": tp["pos"], "toss_player": tp}, true)
			else:
				_log("serve_toss", null, {"toss_pos": tp["pos"], "toss_player": tp}, true)
			_last_serve_toss = tp
			_last_serve_jump = {}
		if not _prev_is_service and srv_flag:
			_log("serve_start", null, {}, false)
		_prev_disable = dis
		_prev_is_service = srv_flag
	for p in _all_players():
		_connect_player(p)
		if _connected_players.has(p):
			var blk := bool(p.get("block_state")) if p.get("block_state") != null else false
			var prev = _last_block_state.get(p, false)
			if blk != prev:
				_last_block_state[p] = blk
				_log("block_state", p, {"on": 1 if blk else 0}, true)
	_prev_ball = _ball_snapshot()


func _mark_action(p, kind: String, typ: int, parry: bool = false, semantic: String = "") -> void:
	_last_action[p] = {"f": Engine.get_physics_frames(), "kind": kind, "type": typ, "parry": parry, "semantic": semantic}


func _on_player_atk(type, is_custom, angle, length, p) -> void:
	var frame := Engine.get_physics_frames()
	var prev := _prev_ball
	var parry := false
	var in_speed := 0.0
	var parry_rule := "legacy_1500"
	var parry_zone_forbidden := false
	if not prev.is_empty():
		in_speed = float(prev.get("spd", 0.0))
		var sht = prev.get("sht", [])
		if sht is Array and sht.size() >= 2 and int(sht[0]) != int(p.team.id):
			# 0.73.2：原生 is_parry_ball() 把弹反门槛从旧的 1500 提到 2000，
			# 且新增了“禁区（no_parry_zone_percent）内不可弹反”。这里读取
			# 原生常量/队伍禁区判定，而不是写死 2000，避免 0.73.1 和禁区误标。
			var rule := _parry_rule_for(p)
			var threshold: float = float(rule.get("threshold", 1500.0))
			parry_rule = "native" if bool(rule.get("native", false)) else "legacy_1500"
			parry_zone_forbidden = _parry_zone_forbidden(p)
			if in_speed > threshold and not parry_zone_forbidden:
				parry = true
	var last_dash := int(_last_dash_frame.get(p, -9999))
	var press_dash := frame - last_dash <= 4
	var bsnap := _ball_snapshot()
	var role := _role_of(p)
	var team_id := int(p.team.id) if p.team != null else 0
	var service_hit := int(prev.get("service", 0)) if not prev.is_empty() else 0
	var prev_touch := _touch_prev_n(frame, 1)
	var prev2_touch := _touch_prev_n(frame, 2)
	var atk_kind := "unknown"
	if service_hit == 1:
		atk_kind = "serve"
	elif prev_touch.is_empty():
		atk_kind = "unknown"
	elif int(prev_touch.get("team", 0)) != team_id or str(prev_touch.get("kind", "")) == "serve":
		atk_kind = "atk_first"
	elif str(prev_touch.get("kind", "")) == "set":
		atk_kind = "attack"
	elif str(prev_touch.get("kind", "")) in ["dig", "passive", "atk_first", "other", "block"]:
		atk_kind = "second_atk"
	elif str(prev_touch.get("kind", "")) in ["attack", "second_atk"]:
		atk_kind = "third_other"
	else:
		atk_kind = "other"
	var source_kind := str(prev_touch.get("kind", ""))
	var source_mode := str(prev_touch.get("mode", ""))
	var source_team_rel := ""
	if not prev_touch.is_empty():
		source_team_rel = "own" if int(prev_touch.get("team", 0)) == team_id else "opp"
	if service_hit == 1:
		source_kind = ""
		source_mode = ""
		source_team_rel = ""
	var first_source := ""
	if atk_kind == "atk_first":
		first_source = "block" if source_kind == "block" else "nonblock"
	var feint_chain := ""
	if atk_kind == "second_atk":
		if source_mode == "passive":
			feint_chain = "zhangbi_touch_to_second_atk"
		elif source_mode == "atk" and bool(prev_touch.get("parry", false)):
			feint_chain = "parry_to_second_atk"
		elif source_mode == "dig" and int(prev_touch.get("air", 0)) == 1:
			feint_chain = "air_dig_to_second_atk"
		if str(prev2_touch.get("kind", "")) == "block" and source_kind == "dig":
			feint_chain = "block_dig_to_second_atk"
	# 触点几何：球/攻手位置、网顶 150；高点/平点分类阈值由离线规则定
	var web_h := float(Game.web_height) if Game.get("web_height") != null else 150.0
	var contact_x := float(bsnap.get("x", 0.0))
	var contact_y := float(bsnap.get("y", 0.0))
	var contact_above := -contact_y - web_h
	var slope: float = contact_above / abs(contact_x) if (contact_above > 0.0 and abs(contact_x) > 1.0) else 0.0
	var below_net := contact_above <= 0.0
	var atk_raw_type := int(type)
	var atk_ang_mag := (angle as Vector2).length() if angle is Vector2 else 0.0
	var atk_custom_angle := bool(is_custom) or atk_ang_mag > 0.001
	var atk_type_known := atk_raw_type > 0
	var extra := {
		"type": atk_raw_type,
		"type_name": _atk_name(atk_raw_type),
		"custom": 1 if bool(is_custom) else 0,
		# 0.4.0 仅补充数据质量标注，不改原始 type：type=0 且角度定向是游戏
		# 出站包只发 angle 造成；原始按键 Normal/Kill 未传到权威/回放，不能伪造。
		"type_known": atk_type_known,
		"type_status": "raw" if atk_type_known else ("custom_angle_type_dropped" if atk_custom_angle else "unspecified"),
		"custom_angle_only": atk_custom_angle and not atk_type_known,
		"type_label": _atk_name(atk_raw_type) if atk_type_known else ("CustomAngle" if atk_custom_angle else "Unspecified"),
		"type_label_basis": "raw_type" if atk_type_known else "derived_from_signal_custom_flag_or_angle",
		"angle": [_r(angle.x), _r(angle.y)],
		"length": _r(length),
		"parry_input": 1 if parry else 0,
		"parry_rule": parry_rule,
		"parry_zone_forbidden": 1 if parry_zone_forbidden else 0,
		"in_speed": _r(in_speed),
		"hit_before": int(prev.get("hit", 0)) if not prev.is_empty() else 0,
		"service_hit": service_hit,
		"press_dash": 1 if press_dash else 0,
		"dash_age": frame - last_dash,
		"air": 0 if p.is_on_floor() else 1,
		"atk_kind": atk_kind,
		"source_kind": source_kind,
		"source_mode": source_mode,
		"source_team_rel": source_team_rel,
		"first_attack_source": first_source,
		"second_self": 1 if (atk_kind == "second_atk" and role == "SecondAtker") else 0,
		"feint_chain": feint_chain,
		"contact_x": _r(contact_x),
		"contact_y": _r(contact_y),
		"contact_h_above_net": _r(contact_above),
		"slope_abs": _r(slope),
		"below_net": 1 if below_net else 0,
		"nonmain_below_net": 1 if (below_net and role != "MainAtker") else 0,
		"team_jump_lead": _team_jump_lead(p),
	}
	if service_hit == 1:
		extra["serve_toss_pos"] = _last_serve_toss.get("pos", [])
		extra["serve_toss_f"] = _last_serve_toss.get("f", -1)
		extra["serve_jump_pos"] = _last_serve_jump.get("pos", [])
		extra["serve_jump_f"] = _last_serve_jump.get("f", -1)
		extra["serve_contact_pos"] = [_r(p.global_position.x), _r(p.global_position.y)]
		extra["serve_contact_rel"] = [_r(contact_x - p.global_position.x), _r(contact_y - p.global_position.y)]
		if not _last_serve_toss.is_empty():
			extra["toss_to_contact_f"] = frame - int(_last_serve_toss.get("f", frame))
		if not _last_serve_jump.is_empty():
			extra["jump_to_contact_f"] = frame - int(_last_serve_jump.get("f", frame))
		_serve_active = false
		_last_serve_toss = {}
		_last_serve_jump = {}
	_mark_action(p, "atk", int(type), parry, atk_kind)
	_tag_touch(p, "atk", int(type), parry, atk_kind)
	_last_attack = {
		"f": frame, "team": team_id, "idx": int(p.index), "role": role,
		"type": int(type), "type_name": _atk_name(int(type)), "kind": atk_kind,
		"first_attack_source": first_source,
	}
	_log("atk", p, extra, true)
	_pending_after.append(_events[_events.size() - 1])


func _parry_rule_for(p) -> Dictionary:
	var has_native: bool = p != null and p.has_method("is_parry_ball")
	var threshold := 1500.0
	if has_native:
		threshold = 2000.0
		var scr = p.get_script()
		if scr != null and scr.has_method("get_script_constant_map"):
			var consts = scr.call("get_script_constant_map")
			if consts is Dictionary and consts.has("PARRY_MIN_BALL_SPEED"):
				threshold = float(consts["PARRY_MIN_BALL_SPEED"])
	return {"native": has_native, "threshold": threshold}


func _parry_zone_forbidden(p) -> bool:
	if p == null:
		return false
	var team = p.get("team")
	if team != null and team.has_method("is_in_no_parry_zone"):
		return bool(team.call("is_in_no_parry_zone", p))
	return false


func _on_player_dig(type, is_cancel, angle, length, p) -> void:
	var frame := Engine.get_physics_frames()
	var team_id := int(p.team.id) if p.team != null else 0
	var dig_raw_type := int(type)
	var dig_ang_mag := (angle as Vector2).length() if angle is Vector2 else 0.0
	var dig_custom_angle := dig_ang_mag > 0.001
	var dig_type_known := not (dig_raw_type == 0 and dig_custom_angle)
	var dig_shown_name := "CustomAngle" if not dig_type_known else _dig_name(dig_raw_type)
	var prev_touch := _touch_prev_n(frame, 1)
	var source_kind := str(prev_touch.get("kind", ""))
	var dig_context := "unknown"
	if source_kind == "serve" or (not prev_touch.is_empty() and int(prev_touch.get("team", 0)) != team_id):
		dig_context = "receive"
	elif source_kind == "set":
		dig_context = "third"
	elif source_kind in ["dig", "passive", "atk_first", "other", "block"]:
		dig_context = "second"
	var extra := {
		"dig_type": dig_raw_type,
		"dig_name": dig_shown_name,
		# 角度定向 dig 的出站包只有 angle/len；权威按 type=0,isCancel=false 执行，
		# 原始 DigType 丢失，标为 CustomAngle 而不是误标 Defend 或硬猜。
		"dig_type_known": dig_type_known,
		"dig_type_status": "raw" if dig_type_known else "custom_angle_type_dropped",
		"custom_angle_only": dig_custom_angle and not dig_type_known,
		"dig_label": dig_shown_name,
		"dig_label_basis": "raw_type" if dig_type_known else "derived_from_signal_angle",
		"cancel": 1 if bool(is_cancel) else 0,
		"angle": [_r(angle.x), _r(angle.y)],
		"length": _r(length),
		"air": 0 if p.is_on_floor() else 1,
		"hit_before": int(_prev_ball.get("hit", 0)) if not _prev_ball.is_empty() else 0,
		"dig_context": dig_context,
		"source_kind": source_kind,
	}
	var semantic := "set" if dig_context == "second" else "dig"
	_mark_action(p, "dig", int(type), false, semantic)
	_tag_touch(p, "dig", int(type), false, semantic)
	_log("dig", p, extra, true)
	_pending_after.append(_events[_events.size() - 1])


func _on_player_defend(on, p) -> void:
	_log("defend", p, {"on": 1 if bool(on) else 0,
		"pos": [_r(p.global_position.x), _r(p.global_position.y)],
		"air": 0 if p.is_on_floor() else 1}, false)


func _on_player_dash(dir, p) -> void:
	_last_dash_frame[p] = Engine.get_physics_frames()
	_log("dash", p, {"dir": [_r(dir.x), _r(dir.y)],
		"pos": [_r(p.global_position.x), _r(p.global_position.y)],
		"air": 0 if p.is_on_floor() else 1}, false)


func _on_player_jump(value, p) -> void:
	var frame := Engine.get_physics_frames()
	_last_jump_frame[p] = frame
	var pos := [_r(p.global_position.x), _r(p.global_position.y)]
	_log("jump", p, {"value": _r(float(value)), "pos": pos,
		"vel": [_r(p.velocity.x), _r(p.velocity.y)],
		"air": 0 if p.is_on_floor() else 1}, false)
	if _serve_active and RoundManager.ball != null:
		var srv = RoundManager.ball.servicer
		if srv != null and is_instance_valid(srv) and srv == p:
			_last_serve_jump = {"f": frame, "pos": pos, "team": int(p.team.id), "idx": int(p.index), "role": _role_of(p)}
			_log("serve_jump", p, {"jump_pos": pos,
				"ball_pos": _ball_snapshot().get("x", 0.0),
				"ball_y": _ball_snapshot().get("y", 0.0),
				"toss_age": frame - int(_last_serve_toss.get("f", frame))}, false)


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
	var frame := Engine.get_physics_frames()
	var extra := {"hit": int(RoundManager.ball.hit_times) if RoundManager.ball != null else 0}
	if player != null and is_instance_valid(player):
		var act = _last_action.get(player, {})
		var mode := "other"
		if not act.is_empty() and frame - int(act.get("f", -9999)) <= 3:
			mode = str(act.get("kind", "other"))
		elif bool(player.is_defend):
			mode = "passive"
		extra["mode"] = mode
		extra["mode_type"] = int(act.get("type", -1)) if not act.is_empty() else -1
		extra["mode_parry"] = 1 if bool(act.get("parry", false)) else 0
		var b = RoundManager.ball
		if b != null:
			var team_id := int(player.team.id) if player.team != null else 0
			var best := ""
			var best_d := 1e12
			for q in _all_players():
				if int(q.team.id) != team_id:
					continue
				var d: float = q.global_position.distance_to(b.global_position)
				if d < best_d:
					best_d = d
					best = _role_of(q)
			extra["nearest_role"] = best
			extra["touched_is_nearest"] = 1 if best == _role_of(player) else 0
			var prev_touch := _touch_prev_n(frame, 1)
			extra["source_kind"] = str(prev_touch.get("kind", ""))
			extra["source_team_rel"] = "" if prev_touch.is_empty() else ("own" if int(prev_touch.get("team", 0)) == team_id else "opp")
		if not _last_block.is_empty() and mode != "block":
			_resolve_block("touch", player)
		_log("touch", player, extra, true)
		_last_touch_event[player] = _events[_events.size() - 1]
		var semantic := str(act.get("semantic", "")) if not act.is_empty() else mode
		if semantic.is_empty():
			semantic = mode
		_push_touch(player, semantic, int(extra.get("mode_type", -1)), mode, bool(extra.get("mode_parry", 0)))
	else:
		_log("touch_none", null, extra, false)


func _tag_touch(p, kind: String, typ: int, parry: bool, semantic: String = "") -> void:
	var e = _last_touch_event.get(p)
	if e is Dictionary:
		var f := int(e.get("f", -9999))
		if Engine.get_physics_frames() - f <= 3:
			e["mode"] = kind
			e["mode_type"] = typ
			e["mode_parry"] = 1 if parry else 0
	var rec = _last_touch_rec.get(p)
	if rec is Dictionary:
		if Engine.get_physics_frames() - int(rec.get("f", -9999)) <= 3:
			rec["kind"] = semantic if not semantic.is_empty() else kind
			rec["type"] = typ
			rec["mode"] = kind
			rec["parry"] = parry


func _on_collide(player) -> void:
	var b = RoundManager.ball
	if player != null and is_instance_valid(player) and b != null:
		var is_block := false
		var block_state := bool(player.get("block_state")) if player.get("block_state") != null else false
		var arms_block := false
		if player.get("is_block") != null:
			arms_block = bool(player.is_block)
		var above := float(b.global_position.y) < -float(Game.web_height)
		if above and (block_state or arms_block):
			is_block = true
		if is_block:
			var frame := Engine.get_physics_frames()
			if not _last_block.is_empty() and frame - int(_last_block.get("f", -9999)) <= 1 and int(_last_block.get("idx", -1)) == int(player.index):
				return
			var role := _role_of(player)
			var team_id := int(player.team.id) if player.team != null else 0
			var atk := _last_attack.duplicate(true)
			var blk_rec := {
				"f": frame, "team": team_id, "idx": int(player.index), "role": role,
				"x": _r(player.global_position.x), "y": _r(player.global_position.y),
				"ball_x": _r(b.global_position.x), "ball_y": _r(b.global_position.y),
				"attack": atk,
			}
			_last_block = blk_rec
			_log("block_touch", player, {
				"block_x_abs": _r(abs(float(b.global_position.x))),
				"block_y": _r(b.global_position.y),
				"above_net": 1 if above else 0,
				"attack_team": int(atk.get("team", 0)),
				"attack_role": str(atk.get("role", "")),
				"attack_type": int(atk.get("type", 0)),
				"attack_kind": str(atk.get("kind", "")),
				"team_jump_lead": _team_jump_lead(player),
			}, true)
			_push_touch(player, "block", 0, "block", false, 0 if player.is_on_floor() else 1)
		else:
			_log("collide", player, {}, false)
	else:
		_log("collide_world", null, {}, false)


func _resolve_block(ev_kind: String, p = null) -> void:
	if _last_block.is_empty():
		return
	var frame := Engine.get_physics_frames()
	if frame - int(_last_block.get("f", -9999)) > 240:
		_last_block = {}
		return
	var b = RoundManager.ball
	var res := ""
	var extra := {"block": _last_block.duplicate(true)}
	if ev_kind == "fall":
		var is_in := bool(b.is_in) if b != null else true
		res = "block_out" if not is_in else "block_end"
		extra["is_in"] = 1 if is_in else 0
	elif ev_kind == "touch" and p != null:
		var bt := int(_last_block.get("team", 0))
		var pt := int(p.team.id) if p.team != null else 0
		res = "own_cover" if pt == bt else "opp_first"
	else:
		return
	extra["result"] = res
	_log("block_result", p, extra, true)
	_last_block = {}


func _on_hit_times_change(value) -> void:
	_log("hit_times", null, {"value": int(value)}, false)


func _on_ball_falled(team) -> void:
	_resolve_block("fall", null)
	var tid := int(team.id) if team != null else 0
	var b = RoundManager.ball
	var in_court := bool(b.is_in) if b != null else true
	_log("fall", null, {"team": tid, "in": 1 if in_court else 0}, true)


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
	if not replay_path.is_empty():
		var out_path := replay_path + ".skills.json"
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
			# 0.4.0 additive（不改 v/schema 与既有 events 语义）：
			# raw_actions = 实际收发 unitInfo 里的 atk/dig 原始字段（含空挥/动作尝试）；
			# raw_results = perfectBlock/perfectBlockRequest 原始事件字段。
			"probe_features": ["raw_actions_v1", "type_loss_annotation_v1"],
			"raw_actions": _raw_actions,
			"raw_results": _raw_results,
		}
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		if f != null:
			f.store_string(JSON.stringify(doc))
			f.close()
			print(TAG, " saved ", out_path, " events=", _events.size(), " raw_actions=", _raw_actions.size(), " raw_results=", _raw_results.size())
		else:
			push_warning(TAG + " 写入失败: " + out_path)
	_active = false
	_events.clear()
	_players_meta.clear()
	_prev_ball = {}
	_pending_after.clear()
	_touch_history.clear()
	_last_block = {}
	_raw_actions.clear()
	_raw_results.clear()
	_raw_seen.clear()


func _exit_tree() -> void:
	_disconnect_all()
