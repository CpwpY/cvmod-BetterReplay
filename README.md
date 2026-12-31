# 回放增强（BetterReplay）

给《赛博排球》的回放系统加料：自动录制、导入/导出、回放锁定/收藏、只看收藏、保存数量上限、播放倍速、回放技术统计；训练时录下的回放会自动标注“训练录像”。作者：CPY。适配版本：0.70 及以上（0.70.3/0.70.4/0.71 见 0.2.5）。

## 0.5.2 适配 0.73.2（2026-12-31）：弹反禁区标签 + 对局设置/后排跳区回放保真

- **SkillMonitor 弹反标签（0.73.2 新规则）**：0.73.2 原生 `is_parry_ball()` 把弹反门槛从旧版 `>1500` 改为 `>2000`，并新增 `team.is_in_no_parry_zone(player)`（由对局设置 `no_parry_zone_percent` 控制，正数从网前起算、负数从底线起算，禁区内即使球速 >2000 也不能弹反）。`SkillMonitor._on_player_atk` 不再写死 2000：有原生方法时读取玩家脚本的 `PARRY_MIN_BALL_SPEED`（当前 2000）并判断是否落在禁区；0.73.1 及更早没有新方法时回退旧门槛 1500。这样 0.73.2 禁区内的来球不会被误标成 `parry_input=1`，0.73.1 的 1500~2000 旧弹反也不会漏标。事件附加诊断字段 `parry_rule`（`native` / `legacy_1500`）与 `parry_zone_forbidden`（0/1）。
- **录制时对局设置写入回放 meta**：0.73.2 新增对局设置 `no_parry_zone_percent`。`RecorderPatch` 在 `_build_meta()` / `save` / `_save` 时把当前 `Game.match_settings.to_dict()` 写入 `meta.match_settings`（包括 `no_parry_zone_percent`、`back_row_count`、`back_row_line_percent`、场地/球网/球大小等）。0.73.1 录制的旧版本 meta 只有旧字段，不含 `no_parry_zone_percent`。
- **回放开始恢复录制设置、结束还原大厅设置**：BetterReplay 在 `replay_started` 时读取 meta 的 `match_settings`，先 `reset()` 再按当前游戏版本认识的键 `replace()`，并更新地图（`apply_match_settings_to_map`，同时保留 ReplayPlayer 冻结的 99999 目标分）；回放结束/退出时还原回放前的大厅设置。这样回放时 `team.is_in_no_parry_zone` 的禁区范围、后排界线、球网/场地等和录制时一致。旧回放没有 `match_settings` 时：0.73.2 上 `no_parry_zone_percent` 回落到默认 0（旧版本本无此规则），其他设置保持大厅当前值；跨版本（例如 0.73.1 录的 meta 缺少新键）会过滤不支持键，不会丢掉整套设置。
- **backRowJumpZone（0.73.2 新同步字段）**：游戏录制器直接录原始 `unitInfo` 包，本轮未改动录制格式；0.73.2 `build_player_init_data/build_player_reliable_data` 新增的 `backRowJumpZone` 自动进入回放包，BetterReplay 的 dig 去重/合成不删该字段。对照发现游戏 `ReplayPlayer._merge_into()` 的合并白名单尚未包含 `backRowJumpZone`，直接拖动进度条（seek）回放时该字段不会从合并状态恢复；0.5.2 按包建立每名球员的 `backRowJumpZone` 变化时间线，在回放开始和每次进度变化后按当前 `played_count` 将值同步回球员（0.73.2 `apply_back_row_jump_front_zone`；旧版本无此方法自动跳过）。旧回放没有该字段时球员保持默认 `-1`。
- **装饰透明度拆分**：0.73.2 的 `SelfAccessoryAlpha/OtherAccessoryAlpha`、`accessory_node.refresh_alpha()/set_hit_dimmed()` 属游戏内部显示；BetterReplay 不读写 `accessory_node.modulate` 或旧 `AccessoryAlpha`，回放暂停/描边/设置逻辑不依赖该 API，实测 0.73.2 回放与结算无脚本错误。新 translation 键与设置页拆分不影响回放。
- **实测**（Godot 4.6 headless，隔离 appdata，真实 0.73.2 / 0.73.1 源码；探针 `mod_projects/BetterReplay_0.5.2_evidence/br_073_probe.gd`）：
  - 0.73.2：**68 PASS / 0 FAIL**（`probe_0732.txt`）；0.5.1 基线同一探针 **14 FAIL**（`probe_0732_baseline_0.5.1.txt`：禁区误标、无 meta.match_settings、回放设置未恢复、seek 后 backRowJumpZone 停在 0/旧值、旧回放 no_parry 默认错误等）。录制 50% 禁区设置 → meta 含 `no_parry=50` 且包中 `backRowJumpZone` 1→0→-1 三次变化；回放恢复 50/40/2、seek 到三个位置分别得到 1/0/-1；再录 no_parry=0 → 大厅 70 下回放仍恢复 0；旧回放无 meta 时 no_parry=0、球员 zone=-1；跨版本缺 no_parry 回放回到 0；回放结束均还原大厅设置。
  - 0.73.1：**34 PASS / 0 FAIL**（`probe_0731.txt`）；0.5.1 基线 **6 FAIL**（1600/1800 旧 1500 门槛被误判为 0 等）。0.73.1 没有原生 `is_parry_ball`/禁区，SkillMonitor 回退 1500，录制 meta 仍写入当时的旧版 match_settings（无 no_parry 键），回放正常。
  - 限制：实测为恢复源码 + Godot 4.6 PC headless 工具场景（非 Android 真机、非 Steam 在线整局）；工具场景启动时游戏自身 `LevelManager`/`GameFlow` 在无主场景下会打印少量初始化脚本报错（早于 mod/探针，和 BetterReplay 无关）；mod 接管后探针阶段无脚本/解析错误。旧 0.5.1 及更早录像没有保存录制时设置，无法事后补回；其 `no_parry` 按 0 处理。

## 0.5.1 仅适配 0.73.0（2026-12-23）：Glow 描边/暂停/seek/结束兜底补完
- 0.5.0 已修托管房房主无回放；0.5.1 补完 0.73 默认 **Glow** 模式：`_monitor_replay_runtime_fx` 同时识别 `defend.perfect_outline`（关闭 Glow 的旧路径）与 `defend.modulate != Color.WHITE`（Glow 2.6→白）。官方 Glow 总时长 0.5s+0.25s=0.75s；冻结 Tween 的兜底改为 **0.85s**（不沿用0.7s提前切淡出）；正常走完/官方 `_clear_perfect_outline()` 复位白则不再监控。暂停/seek/切速/自然结束仍立即调用官方清理（0.73 `_clear_perfect_outline` 会 kill Tween、清 flag、复位 modulate 白）。SkillMonitor/0.15s dig 锁/AI 完美拦网/数据完整性逻辑未改。
- **真实 Steam 0.73.0 实测**：`_br_fix_harness.py + _br_fix_probe_073.gd` **39 PASS / 0 FAIL**（`player_db_work/_br_fix_073_final.txt`）：Glow 触发实际 `modulate=2.6`；~0.67s 仍 active（`1.32` 淡出中，未提前切）；~1.0s 自然复位白；暂停/seek/切速/离开/自然结束清理；人为 kill Tween 的卡死 Glow 在约0.85s后兜底清干净，0.7s前不误清。旧 flag 断言已改为 flag OR Glow 实测，不是放宽隐藏失败。
- **真实 Steam 0.73.0 LAN**：`_br_integrity_lan_probe.gd` host+guest 两真实进程均0.73.0；`lock_val=0.15`；锁期首条客机 dig 被拒不入 host；锁后 typed + 角度 dig 被接受，host 保存回放含2条（typed/角度归一）无首条；guest 自录3条均 `brUnverified`，边界同0.4；保存成功（`_br_integrity_lan_073.out.txt`）。
- **真实 Steam 0.73.0 导出/清理回归**：`_br_export_probe.gd` 97 项功能全过，唯一FAIL是旧探针仍硬编码断言 runtime版本==0.72.10；录制/计数/导出SHA/自动删/取消/删除全部均PASS（`_br_export_073_final.txt`）。`cap/reload` 本轮未在0.73重跑。
- **0.73新设置/重连只读复核**：权威仍以 `Game.is_authority`（`Game.set_host`、`Client` 加入/认领均维护），原生 `ReplayRecorder._is_sync_authority` 未变；0.5.0修复与之一致。新 `match_settings`/后排规则/Glow/AI完美拦网未改 ReplayRecorder 存储格式或信号；0.15s锁由真实 LAN验证。未做Android真机、长时间托管房断线重连或0.73自定义比赛设置完整对局；不声称全部真机场景已验。

## 0.5.0 仅适配 0.73.0（2026-12-23）：托管房房主一局无回放的修复

- **用户现象**：0.73 Android 托管房打一局，回放列表/导出没有该局；自动录制本应开启。
- **根因（源码+0.73 可运行最小探针）**：0.73 托管房的玩家可以是房间 host（`is_room_host=true`），但游戏权威在服务端/agent（`Game.is_authority=false`）。0.4.0 的 `_br_is_game_authority()` 在 `current_room_info` 没有 `authority_id` 时回退成“房主=权威”，又用 `Game.is_room_host` 做收发门控：结果 `_on_receive` 把真正的权威下行当“自己的回包”丢掉，`_on_send` 只把发给权威的本人 team 包当整局（无 ball/Game/比分），保存时被 `_has_playable_content` 判不可播放而丢弃，所以列表/导出什么都没有。**不是自动录制没开，也不是本地化/Glow 导致丢档。**
- **修复**：权威判断只认 `Game.is_authority`（在线/房间；离线 recording 看 `local_authoritative`），与 0.73 `ReplayRecorder._is_sync_authority()` 同口径；`_on_send/_on_receive` 不再要求 `is_room_host`。普通权威、非权威托管房 host、客机、单机、权威回包去重均保持。仅改 `RecorderPatch.gd` 的权威/分支判断；0.4.0 的 host 补录 dig、brUnverified、raw_actions/raw_results、导出/自动删/清理全保留。
- **实测**：0.73.0 恢复源码在 Godot4.6 headless 可运行最小探针（`cybervolley0730/tools/replay_hosted_record_probe.gd` + `zz_br_0730_probe.tscn`，D 隔离 APPDATA）：**0.4.0 托管房 host 录下行 0 包 FAIL；0.5.0 1 包 PASS，权威只录发出1/忽略自己回包、单机不重复，全 PASS**。日志 `player_db_work/_0730_verify_old040/probe.out.txt`、`_0730_verify_probe/probe2.out.txt`。启动0.73加载BetterReplay无脚本错误。**未在 Android 真机/0.73 真正联机房间跑完整对局**；探针是真实0.73脚本环境+模拟托管房状态，不冒充实机。
- **排查/临时办法**：旧0.4.0在这局不会留下可恢复文件（mod没有收到有效整局数据）；只能换0.5.0后在新一局重新录。确认游戏内更新并重开；托管房无需玩家当权威，0.5.0会自动走下行录制。若仍无，查看 `user://replays` 权限/空间及游戏日志是否 `[BetterReplay] 已接管回放清理逻辑`、`[replay] 开始录制`、`[replay] 已保存`或丢弃原因。0.5.0当时未含 Glow 清理；已由 0.5.1 补完并在 Steam 0.73.0 实测。Android 真机未回归。

## 0.4.0 数据完整性修复（2026-12-23）：主机补录客机 dig / 客机不确定自录标记 / 侧车真实动作流

### 先说结论：能修的、修不了的、旧文件会怎样

- **旧录像不能魔法修复**：旧 `.bin` 里缺失的 dig 动作/typed 攻击类型本身没有写入；0.4.0 不改旧文件、不伪造历史。旧场可继续用作已记录的落点、节奏、拍数等数据；缺 dig 的玩家一触保持“不可评”，整场 `type=0` 的攻球类型不再硬叫“Unknown”，下游可按“角度定向/CustomAngle”单独标记或排除，不纳入 Normal/Kill 比例。新录制才享受下面的修复与侧车字段。
- **0.72.10 实测 15 场有效回放审计（只读）**：
  - **缺 dig**：55 个真人-场次里 45 个有 dig 动作，10 个为 0 动作/不可信；这 10 个在分类里都有 22–156 次真实 dig 触球被记成 `handling=unknown`（合计 530 次触球），是动作记录缺失而不是没防球。旧 9 场（0.69.4/0.70/0.70.6/0.71/0.72.6）的 0 动作都是录制者本人（CPY 或逃亡）的旧版自录缺陷，其他队友/对手有 dig；第 10 个是 0.72.10 的 `20261222_144633`（铁鸭小 0 动作、22 次 dig 触球未被归属；录制端 mod 版本未写入 meta，来源 QQ，不能由文件判定是神还是铁鸭小录制，也不能断言是 0.2.9 失效）。其余 5 场 0.72.10 新录（205057/231424/234118/004535/012308）的 19 个真人-场次全部有 dig。旧场没有侧车也无从补回；旧文件仍缺的保持隔离。
  - **攻球 Unknown**：全部 4,096 次实际攻球触球中 741 次 Unknown（18.1%），其中 **659 次（88.9%）是原始包只带角度、类型被游戏丢成 0/Null**；另 82 次全部来自最早的 0.69.4/0.70 两场（附近没录到可匹配 atk 动作，旧版动作字段少）。0.70.6 起所有 Unknown 都是角度包 `type=0`；HMM、lele、一只路过的三三以及部分 CPY/零羽/华阳等在场次里整场或部分触球全 Null。原始 `.bin` 的 atk 仍如实保留游戏发来的 angle-only（本版不能改写成 Normal/Kill）；新增侧车把它明确标为推导标签 **CustomAngle**，不伪装原始类型。
  - **完美拦网字段**：0.72.6+ 8 场有 `perfectBlock` 事件字段，本批原始成功/失败字段更新 177/877 次。该字段是**事件型/稀疏**：只在结果或请求的包出现，某槽没有字段=该时段没有结果事件，不等于 0 次或全部失败；0.71 及以前的 7 场没有该字段是版本能力，不是丢字段，不推断、不补零。新 6 场 v0.72.10 的玩家库 `perfect_blocks` 成功数逐人与原始字段计数一致；更早两场 v0.72.6（232152、000812）的旧档案没有该键/是玩家库旧口径未回填（原始包里有 2 与 32 次成功），不是 mod 丢字段，也不能把缺失当 0。
  - **旧侧车不可靠**：15 场中 6 场无 `.skills.json`；现有 9 场虽可解析为 bt_skills v2，但 `events` 主要是本地信号（defend/serve_start/touch 等），`atk` 事件 0 条、dig 仅 1 条（165427），因为客机本地攻击/垫球在游戏内被抑制、不会触发本地 `on_player_dig/atk`。其中 000812 侧车从 f=125132 才开始（回放 f=43167 起，缺头 81965 帧≈22.8 分钟）、004535 从 f=137090 才开始（缺头 136161 帧≈37.8 分钟）；其余 7 场起点对齐。旧侧车只能作局部参考，不能拿来补全旧 `.bin`。
- **0.4.0 修复内容**：
  1. **权威主机/房主补录客机真人被接受的 dig**：`RecorderPatch.gd` 在权威端不只监听本人，还监听所有 `state=Player` 的远端真人槽的 `on_player_dig`。该信号只在游戏实际执行了 dig 后发出（锁/冷却/位置不合法被拒时没有信号），所以只记被接受的客机 dig，不猜 0.6 秒窗口；权威本地本人仍照常。AI/空位（state≠Player）不录。主机录出的 `.bin` 现在含主机本人 + 客机被接受的 dig，可作主数据；仍**不改网络、不发包**。
  2. **客机/非权威自录修复 + 不确定标记**：旧合成 `dig` 对角度定向包（只有 `angle,len`，无 `type/isCancel`）会因“缺 type”漏录，回显去重也可能对不上。0.4.0 按权威实际执行口径归一化为 `type:0,isCancel:false,angle:[...],len:...` 再写入，并统一去重签名。由于非权威端没有权威回执，**所有客机本人自录合成 dig（typed 和角度）都带 `brUnverified:true`**；这不是原始回放字段被改，而是本 mod 自录条目的诚实标记，游戏回放照常播放并忽略它。主机权威补录/权威本人的 dig 不带此标记。下游可优先采用权威主机录制；客机合成条目可隔离，不再把无回执的幽灵 dig 当已确认数据。
  3. **SkillMonitor 侧车增加真实动作旁路（v2 保持向后兼容，只加字段）**：在原有 `events` 之外新增 `probe_features`、`raw_actions`、`raw_results`。`raw_actions` 直接只读观察真实收发 `unitInfo` 的 `atk`/`dig` 原始载荷（含空挥、动作尝试；带 `f/dir:"out"|"in"/team/idx/name/kind/raw`）。有 `type` 时给 `raw_type/type_label`（原始 type）；只有角度没有 type 时如实给 `type_unavailable:true, type_unavailable_reason:"angle_only_payload", type_label:"CustomAngle", label_basis:"derived..."`，绝不把推导写成原始 type。`raw_results` 记录观察到的 `perfectBlock`(1成功/-1失败)/`perfectBlockRequest` 事件、槽位和方向。既有 `events` 的语义/字段不变；客机自身 `events` 仍可能缺动作，请用 `raw_actions/raw_results`。同一动作可能同时观察到出站与回显（`dir` 不同）或仅出站；拒收的 dig 可能在原始尝试流出现但在接受事件/回放包不出现——这是“尝试”与“已执行”的区别。
  4. **不涉及/未修**：导出/一键清理/暂停/描边逻辑保持 0.3.0/0.2.10。`0.72.10` 客机在完美拦网锁期出站、被权威静默拒绝的 dig 仍会被客机本地先合成（现带 `brUnverified:true`，见“限制”）；彻底消除需游戏权威回执/回显。训练/PvE/离线只捕获 `state=Player` 的本人（AI 不录）；导出/清理仍不会改其他副本。

### 0.4.0 真实双进程 LAN 实测（实际 Steam 0.72.10，D 盘隔离 appdata）

- 探针 `D:/dsh-data/player_db_work/_br_integrity_lan_probe.gd` 经 `_br_lan_harness.py` 启动真实两 `game.exe`（ENet 127.0.0.1，host=`Game.is_authority`，guest 真实入房/开局/发包；游戏原逻辑/信号/网络不变，仅用探针布置可垫球状态）：①完美拦网锁期客机发 typed dig → 主机 `on_player_dig` 不触发、主机回放**不写**；②锁过期后客机再发 typed dig → 主机接受并补录 1 条（`type:0,isCancel:false`）；③客机再发角度定向 dig `dig_rpc(0,false,Vector2(0.6,-0.2),0.8)` → 主机接受并补录 1 条归一化 `type:0,isCancel:false,angle:[…],len:0.8`；④客机本地合成 3 条均带 `brUnverified:true`。保存后的真实文件审计（`_br_integrity_lan_evidence_20261223/`、`_br_lan_saved_audit.json`）：host `.bin` 2 条 dig、0 marker、被拒那一条不在包内；guest `.bin` 3 条合成 dig、3 条 marker（含被拒的幽灵→隔离标记），主机补录/客机合成均无重复。保存的真实 host/guest 录像均能分别用游戏 `ReplayPlayer` 播放前进（`_br_play_saved_probe.out.txt`）。
- 同真实 LAN 还实发了 `atk_rpc(Kill, Vector2(0.7,-0.2))`（出站只剩 angle）与 `atk_rpc(Normal)`：两侧 `.skills.json` 的 `raw_actions` 如实显示角度包的 `type_unavailable/type_label:"CustomAngle"` 与 typed 包的 `raw_type:1/Normal`；`raw_results` 捕捉到 `perfectBlockRequest=true` 与 `perfectBlock=1`（成功）；旧 `events` 在客机端无 atk/dig，新旁路补齐。
- 回归：暂停/描边 36 项全过（`_br_fix_final_0.4.0.txt`），导出/自动删/一键清理 98 项全过（`_br_export_final_0.4.0.txt`），重启持久化 7 项全过、上限 12 项全过（0.4.0 最终重跑）。没有人工鼠标/触摸 UI 验收；LAN 为 1 主机+1 客机 2 真人，多客机未另起三进程实测（代码遍历全部 `Game.players` 真人槽，不依赖槽位 2:1）。
- **限制/须游戏端修**：raw `.bin` 角度攻击的类型丢失无法在 mod 侧恢复原始 Normal/Kill（只在侧车给 CustomAngle 推导标签；要 raw 字段正确需作者游戏端修，见另交游戏端提示词）；客机无回执的幽灵 dig 只能隔离标记，主机 0.4 录制已可绕过；旧场/旧侧车不可恢复；`.skills.json` 新旁路依赖 SkillMonitor 当次会话活跃（正常从录制开头开始，LAN 实测 host/guest 侧车起点与 raw 首帧差≤2）。旧 0.3.0 文件的缺失用旧口径说明，不声称已补。

## 0.3.0 更新（2026-12-23）：导出后自动删除（默认关）+ 一键删除全部未锁定 + 导出数量说明

- **先解释“上限 20，为什么看到 21 个 .bin / 提示导出 41 个文件”**：
  - 保存上限 20 是按游戏回放目录（`user://replays`，电脑上是 `%APPDATA%/Godot/app_userdata/Cyber Volleyball/replays`）里的 **`.bin` 局数**算的，训练录像也算一局；`.skills.json`、`.title` 是附属文件，不单独占名额。
  - 实际核对：目录里当时正好 **20 个 `.bin`**（19 局对局 + 1 局训练录像），配置 `max_replays=20`，没有超限。导出提示旧文案“已导出 41 个回放文件”把复制成功的**所有文件**都算成了“回放文件”：20 个 `.bin` + 20 个 `.skills.json` + 1 个 `.title` = **41 个文件**，实际是 **20 局回放**。
  - 导出目标文件夹里看到 21 个 `.bin`/43 个文件：因为旧版导出**只会覆盖同名文件，从不清理目标文件夹里的旧导出**。其中多出来的 `replay_20261218_221721.bin` 和它的 `.skills.json` 是更早一次导出留下的旧副本（游戏回放目录里已经没有它）。不是上限失效。
  - 0.3.0 起提示改为：**“已导出 N 局回放（共 M 个文件：X 个 .bin、Y 个 .skills.json、Z 个 .title）”**，导出按“局”完整成组处理，不再把孤立的附属文件当回放导出。上限规则保持：超出时从最老的未锁定/未收藏回放开始删，最新一条与锁定/收藏不动；**锁定/收藏超过上限时总数可以超过 20**（受保护的不会被删）。
- **新增①：导出成功后自动删除本地未锁定回放（默认关闭，安全优先）**
  - 开关位置：首页「回放」→ 设置 → **“导出成功后，自动删除本地未锁定的回放”**（默认**不勾选**；保存后写入 `user://BetterReplay.json`，重启保持）。
  - 开启后，对**本次导出**的回放（「导出所选」或「导出全部」）：只有该局 `.bin` 和它实际存在的 `.title`、`.skills.json` 全部复制完成并通过 **SHA-256 一致性校验**，且整次导出没有失败/部分失败，才删除本地对应文件；删除包含 `.bin`、`.skills.json`、`.title` 并刷新列表。
  - **这些情况绝不自动删**：开关关闭；锁定或收藏的回放；正在播放的那局；导出目录不可写/单文件失败/任意一局只导出了一部分时，**整批本地回放全部保留**；删除任一关联文件失败时保留该局并提示失败。被删的只会是“未锁定、未收藏、不在播放且本次完整导出成功”的回放。
  - 自动删除只清**本地游戏回放库**，不会删你在导出文件夹里的 `.bin` 等副本；也不清导出文件夹里以前留下的旧导出文件。
- **新增②：设置 →「删除全部未锁定回放…」**
  - 位置：回放 → 设置 → 清理本地回放 → 点击「删除全部未锁定回放…」。按钮会先弹出二次确认，写清将删除几局/约多少空间，并明确“锁定/收藏的回放不会删除”。
  - 点**取消**不删任何文件；点**确认删除**会删除游戏回放目录里的全部未锁定且未收藏回放（含训练录像）及其 `.skills.json`/`.title`，刷新列表/空状态和占用。**锁定、收藏、正在播放的回放会保留**；若没有锁定回放则全部清空。当前正在录制的新回放还没保存、不在列表里，不会被这次清理影响。
  - 此操作不可恢复，但**不会删除你已经导出到其他文件夹的副本**；只清理本地库。删除结果会用提示写明删了几局、释放多少空间、保留几局锁定/收藏。
- **实测（Steam 0.72.10 + Godot 4.6 + D 盘隔离 appdata/隔离导出目录）**：主流程探针 98 项全过（默认关导出完整/计数 3 局 8 文件、开启后「导出全部」和「导出所选」都只删本次完整导出成功的未锁定并保留锁定/收藏与其他未选回放、部分失败整批不删且重试成功、二次确认取消不删/确认只删未锁定、无锁定全清空、播放中保留、重启后设置与保留项持久化）；另跑上限探针 12 项全过（21→20 并删最老及侧车；22 个含 3 锁定→20；21 个全锁定→保留 21）、重启核对 7 项全过；导出与自动删除前后旧版暂停/描边 36 项回归全过。证据在 `D:/dsh-data/player_db_work/_br_export_final_0.3.0.txt`、`_br_cap_final_0.3.0.txt`、`_br_export_reload_final_0.3.0.txt`、`_br_fix_final_0.3.0.txt`。
- **已知限制**：上限保护是“锁定/收藏/最新一条优先”，所以全锁或锁定多于上限时 `.bin` 总数可高于设置值（这是既有设计，不自动解锁或强删）；`.title`/`.skills.json` 不计入 20 局上限。0.72.10 完美拦网 0.6 秒 dig 锁期客机出站被拒仍可能被 0.2.9 式客机自录写成幽灵 dig 的问题，因游戏没有给客机权威确认/回显，本版**未改自录协议**，仍待游戏侧配合；详见下方 0.2.10 说明与项目档案。

## 0.2.10 修复（2026-12-22）：回放不能暂停 + 0.72.10 完美拦网描边残留

- **现象**：更新到 0.72.10 后，回放播放中点回放栏的暂停按钮没有反应、进度继续走；画面里的完美拦网（完美格挡，新版的 `perfect_outline` / 亮线）特效在回放中残留，暂停时尤其明显，seek、切倍速或播完后也可能还亮着。
- **根因（两个都在回放控制/清理侧，不改游戏本体）**：
  1. **暂停被 0.2.9 自己清掉**：0.72.10 原生回放栏的暂停/继续按钮就是切换 `Game.is_stop = not Game.is_stop`；按下时游戏会把 `time_scale`、`Engine.time_scale` 设 0，回放器据此停住。0.2.9 为防旧版残留暂停，在回放期间每帧把 `Game.is_stop=false`、`time_scale=1` 等写回，于是暂停刚按下就被撤销，按钮闪回“暂停”、进度继续走。
  2. **新完美拦网的限时描边被冻结/生命周期不清**：0.72.10 在回放收到 `perfectBlock` 成功结果时显示 `defend.perfect_outline`，靠一个 0.5 秒 Tween 回调清除；这个 Tween 没有忽略时间缩放，暂停把 `Engine.time_scale` 设 0 后它不再走时，亮线一直留在屏幕上；原版 `ReplayPlayer.stop()/seek()` 与 0.2.9 的结束/倍速/切回放也不清已经亮起的描边。
- **修复（0.2.10，`BetterReplay.gd`）**：
  - 保留开播时一次性清残留暂停；播放期间**不再清 `is_stop` 和非正时间尺度**，把暂停/继续交还原生回放栏。原生 `1.0x` 与手动驱动的 `2.0x` 等非 1x 倍速都能停、能继续。
  - 在**暂停、开播/切回放、自然结束/停止、用户 seek（点击/拖动进度条）、切换倍速**时，对场上球员调用 0.72.10 `Player._clear_perfect_outline()`（自动结束旧描边 Tween 并熄灭 `PerfectLine`）；旧版本没有该接口会自动跳过。
  - 回放播放中另加 0.7 秒兜底：若完美拦网描边仍亮且其 Tween 被冻结/丢失，自动回收；新一次成功会创建新 Tween，计时重新开始。只在回放中生效，不改实战表现、命中、网络、回放格式或自录逻辑。
- **实测**（实际 Steam **0.72.10**、Godot 4.6、headless 固定 60fps、`D:/dsh-data/cybervolley-collection/_br_fix_test` 隔离 appdata，探针 `D:/dsh-data/player_db_work/_br_fix_probe.gd` + `_br_fix_harness.py`）：
  - 修复前（0.2.9 备份）：按原生暂停后 `is_stop` 从 true 被清回 false、`played` 69→83 继续推进；暂停时描边 `flag=true / visible=true`；UI seek、切 2.0x、自然播完后描边仍 `visible=true`；模拟 Tween 丢失后 50 帧仍亮。
  - 修复后（0.2.10）：暂停后 `is_stop=true`、`time_scale=Engine.time_scale=0`、`played` 66→66 冻结、描边 `flag=false / visible=false`；继续后恢复推进；暂停中拖动进度条再继续正常；2.0x 手动驱动下暂停/继续正常；点击进度条/切倍速/播完/Replay Again/退出都能清描边；模拟 Tween 丢失 50 帧内被兜底清除。共 36 项检查全过，无脚本解析/运行错误。
- **玩家怎么用**：在游戏内模组市场把 BetterReplay 更新到 **0.2.10** 后重开游戏即可；回放栏就是原来的暂停/开始按钮。已有的回放文件无需重录——暂停和描边清理是播放时逻辑。若市场仍显示旧版，请确认版本号是 0.2.10 再试。
- **已知限制（本版未改）**：0.72.10 成功完美拦网会让权威球进入约 0.6 秒的防连垫锁；客机/非权威在这个窗口发出的 `dig` 会被主机拒绝，但 0.2.9 的客机自录从本地 `to_host` 提取，可能把被拒的这次尝试也写进客机本地录像（主机回放没有）。0.2.10 聚焦暂停与描边两个玩家反馈，未改客机 dig 自录/去重协议：缺少权威确认时贸然抑制可能漏录真实 dig，因此没有用猜测窗口绕过；需要真实线上主机+客机新录进一步验证后再单独适配。旧版已录的回放无法事后修补。

---

## 0.2.9 修复（2026-12-22）：在线主机/客机录制者本人没有 dig（0.2.8 绑定时机 bug）

- **现象**：2026-12-22 导出的新批次（0.70.6 / 0.72.6）里，录制者本人仍无 dig：CpwpY 在 `20261221_232152`、`20261222_000812`（host）与 `20261219_165427`、`20261219_171149`（guest）四场 `dig_actions=0`，而其他真人都有 dig；玩家库只能把 CpwpY 的一触标为不可信（合并 CPY 后 4 个新场仍无法用于一触统计）。
- **两层原因**：
  1. 录制机当时实际安装的是 **0.2.3**（旧版无自录 dig）；0.2.8 的思路本身要装上才生效。
  2. **0.2.8 的绑定时机有 bug**：只在 `Game.on_start_game` 信号里绑定一次 + 一次 `call_deferred`。在线开局 `start_online_game()` 先 `await start_game()`（发出 `on_start_game`）→ 之后才 `load_new_player()` / 设置 `Game.cur_player`；0.2.8 在信号时 `Game.players` 还是空的，`_br_bind_local_players()` 见到空 Array 直接 return，连 `cur_player` 兜底都不看 → 本机真人一个也没绑上，`_br_on_local_dig` 永远不触发。离线实测 0.72.6 同样复现：`after start_game: rec_recording=true packets=11 bound=0 local_keys={}`（false 绑定）。
  3. 线上 **guest** 的 `Player.dig()` 在 `Game.is_host_handler=false` 时可能提前 return，`on_player_dig` 不发射；只监听该信号的 0.2.8 对客机也不可靠。
- **0.2.9 修复**（`RecorderPatch.gd`）：
  - **持续轻量重绑**：录制器 `_process` 在 `is_recording / is_in_room / is_game_started` 期间每 2 帧调用 `_br_bind_local_players()`；`_record()` 入口也会先绑一次。候选 = `Game.players` + `Game.cur_player` + `Game.cur_player_2p`，不再因 `players` 为空提前 return；每次重建 `_br_local_keys`，换队/换位后旧 key 不会被当成本人。`Game.game_ended/on_back_title` 置 `_br_ended` 停止轮询，下一局 `on_start_game` 复位。
  - **主机（权威）自录**：本机真人 `on_player_dig` → 合成标准 `unitInfo.data.team[tid][idx].dig` 包 `_record()` 写入本地录像（与 0.2.8 同格式；含 type/isCancel/angle/len）；±8 帧重复过滤继续保留，`_record()` 过滤广播/回显里的重复本人 dig。
  - **客机 / 非权威房主自录**：`_on_send("to_host", data)` 里不录整包（只含自己 team，会成坏回放），改为从发出的 `data.team` 中只提取 `_br_local_keys` 本人槽位的 `dig`，合成同样标准包写本地录像；不取别人的 dig。它和 `on_player_dig` 两个入口谁先到谁注入，后到的被 ±8 帧日志/包检查去重。
- **实测**（当前 Steam 游戏 **0.72.6**、Godot 4.6、隔离 appdata + headless，工作区 0.2.9）：
  - 修复前（0.2.8）：开局后 `bound=0 local_keys={}`，手动触发 `on_player_dig` 后 `found_own_dig_packets=0`。
  - 修复后（0.2.9）：开局后 `bound=1 local_keys={"1:1":true}`；触发 `on_player_dig` → 写入 1 个本人 dig 包（`f=162, tid=1, idx=1, type=0`）；同动作重复触发不再增加；主动 `_br_unbind_local_players()` 后等 6 帧自动重绑回 `bound=1/keys={"1:1":true}`。
  - 客机路径：模拟 `_on_send("to_host", {team:{1:{1:{dig:type1},2:{dig:type0}}}})` → 只注入本人 `1:1` 的 type1 包，`1:2` 别人的 dig 未被写入；随后同一 `on_player_dig(type1)` 被去重，不重复；再来一个不同的 `type0` 正常新增。
- **注意**：
  - **已有的四场新回放仍然没有 CpwpY 的 dig，无法事后补**（只能按不可信处理；要用一触标签需等修复后新录的场次）。请更新到 **0.2.9**（并确认设置/市场版本）后再录。
  - 本次只修录制侧；玩家库 `.skills.json` 自动接入仍是 P0 未做；验证新录像：玩家库 `actions.csv` 里录制者本人 `dig` 数 >0（或 `dig_actions>=1` 且可信），回放播放无重复 dig。
  - 不改 `.bin` 格式/网络协议；只写本地录像。

---

## 0.2.8 更新（2026-12-21）：本地自录录制者自己的 dig（修“guest 无 dig”）

- **问题**：0.70/0.71 回放里，录制者本人（guest）的 `dig` 永远是 0，而其他真人的 dig 都有（131511 逃亡 0 / CPY 14 / 零羽 2；193817 CPY 0 / 逃亡 17；171419 逃亡 0 / XLightGod 786 / 零羽 55）。玩家库因此只能对“别人的 dig”打一触标签（好一！/弹反/帝国/摘球）。
- **根因**：`dig` 只由非权威玩家在 `build_player_reliable_data()` 的 `else` 分支上报；权威/主机收到别人 dig 只 `async_dig` 播放、不回传发送者；ReplayRecorder 只录收到的包/自己的广播，没有本地监听自己的 `on_player_dig`。`atk` 两分支都有所以不缺失；`jumpPress` 同 dig 一样只在 guest 分支，也缺（0.2.8 暂只补 dig）。
- **修复**（`RecorderPatch.gd`）：
  - 开局后绑定本地真人球员（`is_local`/`cur_player` 且 `state==Player`，不绑 AI/远端），监听 `on_player_dig`；
  - 回调里合成标准包 `{"type":"unitInfo","data":{"team":{tid:{idx:{"dig":{"type","isCancel","angle","len"}}}}}}`，用 `_record()` 写进**本地录像**（`Engine.get_physics_frames()` 即触球帧）；只写本地、不发送网络、不影响其他玩家；
  - 去重：同一 `team:idx` 在 ±8 帧内已有相同 `dig`（回显/本地上报）就跳过；并重写 `_record()`，把所有来源里“已本地自录”的本人 dig 回显/广播过滤掉（保留同包的 ball/Game/其他球员），避免权威/本地模式下重复；
  - 角度/长度：`angle != 0` 时带 `angle`/`len`，零角度只带 `type/isCancel`。
- **实测**（`br_p1_test`）：本地 fake 球员（Team 1 / idx 2 / Player）绑定成功；远端/AI 不绑定；触发 `on_player_dig` 写入 1 包；同帧重复触发不重复写；带 ball 的回显包只保留 ball、去掉 own dig；只有 own dig 的回显包整包丢弃；远端（队 2）dig 正常保留；带 `angle/len` 的 dig 正确写入；unbind 清空绑定/日志。
- **注意**：
  - 只对 **BetterReplay 0.2.8+ 录的新回放**生效；旧回放（131511/171419/193817 等）自身没有本人 dig，无法补；旧文件仍按原样（玩家库继续标 `untrusted`，或用手上的 `.skills.json` 侧车补——见 `player_db/策划稿_修复回放guest无dig_20261221.md` 的 P0）。
  - `jumpPress` 仍未自录（玩家库暂不用；后续可同机制补）。
  - 不改 `.bin` format/version，不改网络协议；ReplayPlayer 0.70+ 直接认 `dig` 包。
- **如何确认新回放修好了**：录一局后看玩家库 `actions.csv` 里录制者本人（guest/host）`dig` 数 >0，约等于 `.skills.json` 的 `ev=="dig"` 数；回放播放无重复 dig/无报错。

## 0.2.7 更新（2026-12-20）：服务器托管房里“非权威房主”回放整局无球/无比分

- **根因（CPY 自己的回放 `replay_20261220_131510.bin`）**：这是一场**服务器托管房**（`meta.player_names` 里有 `服务器托管`，`authority_id` 是服务器/agent 而不是房主 CPY）。原版 `ReplayRecorder` 按“房主 = 权威”设计：
  - `_on_send` 只要 `Game.is_room_host` 就记录，但 CPY 作为非权威房主发给权威的包只有**自己的 `team` 包**（`1:2` 的 pos/vel/name/ping），没有 `ball`、没有 `Game`、没有其他球员；
  - `_on_receive` 只要 `Game.is_room_host` 就 return，把权威（服务器/agent）下发的完整 `unitInfo` 全丢掉。
  - 结果 CPY 自己的回放 51,553 个包全是 `team` 包（只含 1:2），`with_ball=0`、`with_game=0`、`score` 事件 0 → 整局球停在初始位置、比分 0:0。逃亡是 guest，`_on_receive` 正常录到权威广播，所以他的文件有球/比分（只有局间 18.5s 空帧问题，已在 0.2.5 修）。
- **修复**：`RecorderPatch.gd` 重写 `_on_send`/`_on_receive`，新增 `_br_is_game_authority()`（在线时以 `is_authority`/`authority_id` 为准，不能拿可能残留的 `local_authoritative` 判断）：
  - 权威房主：照旧 `_on_send` 记录自己广播、忽略回包；
  - **非权威房主（服务器托管房）**：`_on_send` 不录自己的 team 包，`_on_receive` 录权威下发的完整 `unitInfo`（与 guest 一样）；
  - guest：照旧录 `_on_receive`；
  - 本地离线模式：走 `_physics_process` 的 `build_local_sync_packet`，不受影响。
- 模拟验证（BetterReplay 0.2.7 测试）：托管房主 `_br_is_game_authority()=false` → 只记录收到的权威包（keys=`["ball","Game","team"]`）；权威房主 → 只记录自己发出的广播；guest → 记录收到的广播。
- **注意**：CPY 已经录坏的 `replay_20261220_131510.bin` 里没有球/比分数据，无法事后补回；更新 0.2.7 后重录一局才有完整回放。逃亡发来的 `replay_20261220_131511.bin` 本身有完整数据，用 0.2.7 可直接看（局间空档已压短）。

## 0.2.6 更新（2026-12-20）：主机端整局卡住（开局 timeScale=0）/ Engine 时间尺度残留

- 在 0.2.5 的基础上，回放一开始（`replay_started`）就强制清掉 `Game.is_stop`、`Game.time_scale<=0`、`Game.command_time_scale<=0`，并额外把 **`Engine.time_scale<=0` 直接拉回 1.0**（以前只改 `Game.time_scale`，正常会同步 Engine；极端暂停/切场景残留时 Engine 可能还停在 0）。
- 针对**主机端录的回放**：主机从开局 loading 开始录，文件开头可能带 `timeScale=0` 包；0.2.3（没守卫）一进场就被冻住，整局球悬空、比分不动；0.2.6 在回放开始时清掉、每帧守卫继续兜底。
- 0.2.5 的“局间空帧压缩（>1.5s→0.4s）+ 名字时间线”保留。
- 说明：0.2.6 写的时候还没拿到 CPY 自己的 `.bin`；之后拿到 `replay_20261220_131510.bin`，已定位真正根因（托管房非权威房主只录到自己的 team 包）并在 **0.2.7** 修复。

## 0.2.5 更新（2026-12-20）：修“局间长停顿球停在空中” + 回放名字时间线

- **定位**：0.71 回放里换局等待时，录制端会停止发包（`Engine.get_physics_frames()` 的空帧段），并发出 `Game.timeScale=0`。0.2.4 的清零守卫能把 `time_scale` 拉回 1，但 `ReplayPlayer` 是按**帧号逐帧推进**的：它仍要等完这段空帧。实测 `replay_20261220_131511.bin` 里 set 1→2 之间 **f=12740→13853（1113 帧 ≈ 18.5 秒）没有包**，且前一包 `timeScale=0.0`；表现就是球停在上一帧位置、比分 0:0 不动约 18.5 秒（0.2.3 没守卫时更久/卡死）。
- **修复**：回放开始（`replay_started`）时扫描包帧号，把**超过 90 帧（1.5 秒）的帧空隙压到 24 帧（0.4 秒）**，后续帧整体平移；正常回合内 ≤1.5 秒的间隔不动。`ReplayPlayer` 的 `first_frame`/游标/进度/统计索引不受影响（只改帧号，不改包顺序）。
- **名字时间线兜底**：从回放包的 `team[tid][idx]["name"/"seat"]` 建时间线；统计面板显示/同步时按当前回放进度取最新记录的名字。换人空档期仍显示上一位选手名字而不是 `SubAtker`（英雄 id）；有后续改名包时自动更新。
- 实测 0.71 回放（**逃亡发来的文件** `replay_20261220_131511.bin`；其 `meta.player_names` 是 CPY(host)、零羽纸鸢、逃亡，2:2 第一局显示零羽纸鸢、第二局起显示逃亡）：0.2.4 在 `played=1167` 卡住 18.5 秒（球 (-1019,-315) 原地缓慢漂移、比分 0:0）；0.2.5 在 real=36s 已 `played=1214` 越过空档，随后进入第二局正常推进；名字从 `零羽纸鸢` 在 real≈46s 更新为 `逃亡`，统计面板同步。原 0.2.4 的清零守卫保留。
- 注意：如果某条回放文件里**从头到尾只有旧名字**（包内没有后续 name 包），那只能显示文件里记录的名字；这不是显示错误，需要该文件本身或录制端更新名字。

## 0.2.4 更新（2026-12-18）

- **修 0.70.3/0.70.4 回放冻住**：0.70.3 起房间收尾/回到标题会把 `time_scale` 置 0 或残留 `is_stop=true`；如果回放播放过程中又碰上这些状态，`ReplayPlayer` 会整段不推进，表现为**球停在球网上空不动、比分不动/异常**。现在回放播放期间每帧检查并清掉这些残留（只清非正时间尺度和暂停标记，保留回放自身的慢动作 `timeScale`，如 0.4）。
- 已用 Steam 版 0.70.3（`game.exe`）实测：正常回放、0.70.3 录制的比赛回放、大回放均可播；模拟回放中途 `is_stop=true/time_scale=0` 后，0.2.4 能自动恢复继续播完。
- 若升级 0.2.4 后某条回放仍然球不动，多半是那条回放文件本身是静止/残缺录像（例如训练还没发球就结束）；把那条 `.bin` 发给作者可进一步定位。

---

## 0.2.3 更新（2026-12-18）

- **隐藏比赛数据记录更完整**（界面不显示，不影响观战，导出时随回放一起带出）：
  - 一触处理：摘球/空摘/张臂被动、攻球动作类型、弹反输入、挑球、扣球前冲刺；
  - 二触/三触：二触直攻、二传自己二触攻、假动作链条、背传方向与目标落点；
  - 拦网：拦网触球、拦后结果（对手第一触/己方保护/拦回出界等）；
  - 发球：抛球位置、起跳位置、击球点与人球相对位置；
  - 攻球触点几何（高点/平点球判断所需）、拦网/保护时的队友起跳提前量等。
- 仅对你之后新录制的回放生效；旧回放文件本身没有这些记录。
- 0.2.2 的大回放内存优化保留。

---

## 0.2.2 更新（2026-12-18）

- **大回放更稳**：优化了回放结束、切换回放时的内存占用；播完/停止回放后会及时释放整份回放数据，避免大文件回放（约 100MB 以上）播放或切换时卡退。
- **大回放不再卡顿**：回放技术统计对超大回放不再做全量扣球动作扫描，优先保证播放流畅。
- **隐藏比赛数据自动记录**：录制回放时会自动顺带记录一份本场技巧数据（界面不显示，你不需要查看）；导出/导入回放时它会随回放一起带出/带入，方便把整场录像发给作者分析。对观看、倍速、统计和回放列表没有影响。
- 训练录像仍自动保存并标注“训练录像｜…”。

---

## 功能一览

- **自动开启录制**：装了这个 mod 后，回放录制保持开启；不用每次手动去菜单里开。
- **导入录像**：回放列表标题栏有「导入录像」按钮，可以选外部 `.bin` 回放导入到游戏回放目录；同目录下的标题文件会自动带入。手机调用系统文件选择器，电脑用系统文件对话框。
- **回放锁定 / 解锁**：锁定的回放不会被自动删除。
- **回放收藏 / 取消收藏**：列表里用 ★ 标记；**收藏一条回放时会自动锁定（🔒）**，避免被保存上限清理掉。取消收藏不会自动解锁（仍保留 🔒），需要时再手动解锁。
- **只看收藏**：回放列表底部栏有「★ 只看收藏 / 显示全部」按钮，一键只看收藏的回放；没有收藏时会显示提示。
- **回放导出**：选中某条回放点「导出所选」；不选任何回放时点「导出全部」。导出时会连同标题和隐藏比赛数据一起带出。
- **保存数量上限**：可设 1–999（默认 20）。超过上限时自动从最老的未锁定、未收藏回放开始删，刚保存的最新一条不会被删；锁定或收藏的回放会自动跳过，所以锁定/收藏多了总数可以超过上限。
- **回放倍速**：回放进度条上多一个倍速选择，支持 0.1x / 0.3x / 0.5x / 0.8x / 1.0x / 1.5x / 2.0x / 3.0x / 5.0x。
- **回放技术统计**：回放时左上角显示记分牌式统计面板——双方比分、每名球员的扣球得分 / 拦网得分 / 发球得分 / 进攻次数 / 总得分；进度条上的「隐藏统计 / 统计」可开关。
- **训练录像**：装了 BetterTraining 时，训练里录下的回放会自动保存并标注“训练录像｜…”，与对局录像区分；导出时同样一起带出，方便把训练录像发给别人反馈问题。

---

## 怎么用

### 回放列表

首页 →「回放」会看到：

- 标题栏右侧多出 **锁定**、**收藏**、**导入录像**、**导出**、**设置** 五个按钮。
- 底部栏多出 **★ 只看收藏**（开启后变成「显示全部」）。
- 先点一条回放选中它，再点锁定 / 收藏 / 导出所选。收藏后锁定按钮会显示「已锁定」；取消收藏后锁定按钮恢复为可手动解锁的「解锁」。
- 不选回放时，导出按钮会变成「导出全部」。
- 设置里可以改保存数量上限；保存后立即按新上限清理一次。

### 导入外部回放

1. 点回放列表标题栏的 **导入录像**。
2. 在弹出的文件选择器里选一个 `.bin` 回放文件（电脑是系统文件对话框；手机用系统文件选择器 / 文件管理器）。
   - 从本 mod「导出」出来的回放，同目录下的标题文件会自动一起导入。
   - 也兼容外部整理好的 `replay_xxx.title` 标题文件。
3. 文件会复制到游戏回放目录（不会覆盖已有回放），随后列表自动刷新并取消「只看收藏」筛选，方便直接看到新导入的回放。
4. 不是有效回放格式的 `.bin` 会被拒绝；如果选中的文件本来就在游戏回放目录里，不会重复复制，只刷新列表。

### 回放播放

- 播放回放后，底部进度条上多一个倍速下拉框和一个「隐藏统计 / 统计」按钮。
- 左上角技术统计面板会跟着回放进度实时更新；拖动进度条、后退重放、暂停都会跟着变。
- 统计里的“扣球 / 拦网 / 发球”来自游戏本身的回放数据；“进攻”按回放里记录到的扣球动作次数统计（不含传球类的取消动作）。
- 超大回放（约 10 万包以上）为保证播放流畅，技术统计里的“进攻”次数不再全量扫描，其他统计照常显示。

### 导出目录

导出时会复制回放、同名标题文件（以及隐藏比赛数据）到：

- **手机**：`/storage/emulated/0/Android/data/com.sbpq.cybervolleyball/files/Download/CyberVolleyReplays/`
  - 系统文件管理器可能看不到 `Android/data`，可用 MT管理器、ZArchiver 打开；
  - 或用数据线 + adb：
    `adb pull /sdcard/Android/data/com.sbpq.cybervolleyball/files/Download/CyberVolleyReplays/ D:\replays`
- **电脑 Windows**：系统「下载」文件夹下的 `CyberVolleyReplays/`。

导出成功后屏幕会显示目录路径。导入时文件选择器会优先打开这个导出目录（如果存在）。回放里包含玩家名字、角色、聊天记录等对局数据，分享给别人前注意是否需要脱敏。

---

## 设置

- 设置会记住你的保存数量上限、播放倍速，以及每条回放的锁定 / 收藏状态。
- 旧版本里“已收藏但没有锁定”的回放，会在加载时自动补成已锁定；保存上限清理时也会把收藏视为受保护。
- 删除这个 mod 时会清掉本 mod 的设置；已导出的回放文件不受影响。
- 卸载/禁用这个 mod 会恢复游戏原本的自动清理逻辑和回放播放速度。
