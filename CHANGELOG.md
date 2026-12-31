# BetterReplay 更新日志

## 0.5.2 — 2026-12-31（适配 0.73.2）

- `SkillMonitor.gd`：弹反标签不再写死 2000。0.73.2 有原生 `is_parry_ball` 时读取 `PARRY_MIN_BALL_SPEED`（当前 2000）并检查 `team.is_in_no_parry_zone(player)`；0.73.1/旧版回退旧 1500 门槛。事件新增 `parry_rule`、`parry_zone_forbidden` 诊断字段；禁区内的来球不再被误标为 `parry_input=1`。
- `RecorderPatch.gd`：回放 meta 新增 `match_settings`（录制时 `Game.match_settings.to_dict()`，含 0.73.2 `no_parry_zone_percent`），在 `_build_meta`、`save`、`_save` 三处捕获；保留原始 `backRowJumpZone` 同步字段。
- `BetterReplay.gd`：回放开始恢复 meta 中录制时的对局设置（先 reset 再按当前版本支持的键 replace；应用地图但保持 ReplayPlayer 冻结的目标分 99999），结束/退出还原大厅设置并刷新 `match_settings_changed`。旧回放无 `match_settings` 时 0.73.2 的 `no_parry_zone_percent` 默认 0、其余保持大厅；跨版本缺新键不会整包失败。
- `BetterReplay.gd`：按包建立 `backRowJumpZone` 时间线，在回放开始/进度/seek 后同步回球员，补偿 0.73.2 `ReplayPlayer._merge_into()` 白名单未含该字段导致 seek 后跳区值丢失；旧回放该字段默认 -1。
- 0.73.2/0.73.1 隔离源码实测：0.73.2 68 PASS/0 FAIL（0.5.1 基线 14 FAIL），0.73.1 34 PASS/0 FAIL（0.5.1 基线 6 FAIL）；验证 no_parry=50 与 no_parry=0 录制→回放、旧回放缺字段、跨版本缺 no_parry、seek 1→0→-1、结束还原大厅。未做 Android 真机与 Steam 在线整局。

## 0.5.1 — 2026-12-23（仅 0.73.0）
+
+- 0.73 Glow 回放特效兜底：识别 `defend.modulate != WHITE`，`REPLAY_GLOW_FALLBACK_SEC=0.85` 晚于官方0.5+0.25=0.75s；正常淡出不误切，被冻结的 Tween 在0.85s后由 `_clear_perfect_outline` 清；保留旧 `perfect_outline` flag（关闭Glow）路径。暂停/seek/切速/暂停退出/自然结束清理保留。
+- 真实 Steam 0.73.0：Glow回归39/0；真实双进程LAN录制 host接受 typed+角度、锁期拒收、guest标记隔离，通过；导出/清理回归功能97过（唯一旧版本断言已注明）。0.5.0 托管房 host 录制修复继承；Android真机未测。
+
+## 0.5.0 — 2026-12-23（仅适配 0.73.0）
+
+- 修复 0.73 托管房房主无回放：`_br_is_game_authority` 不再用 `is_room_host`/缺失 `authority_id` 回退，严格按 `Game.is_authority`（离线 local_authoritative）；发送/接收分支按同一权威口径，托管房 host 正确录权威下行，不再误录 own team 后丢弃。
+- `RecorderPatch.gd` 单点修复；0.4.0 数据完整性与导出/清理功能继承。0.73 恢复源码跑通最小探针：0.4.0 FAIL(0包)→0.5.0 PASS；Android 真机未测。
+
## 0.4.0 — 2026-12-23（数据完整性）

- 主机/房主权威录制：除本人外补录所有 `state=Player` 远端真人被游戏实际接受后的 `on_player_dig`（含 typed 与角度定向 dig）；被拒/锁期无信号不录、不猜窗，AI 不录；权威主机回放可用于完整 dig 主数据。
- 客机/非权威本人自录：修复角度定向 dig（出站只有 angle/len）被漏录及回显去重不匹配；归一化为权威执行口径 `type:0,isCancel:false,angle,len`；所有客机本人合成 dig 加 `brUnverified:true`（无权威回执，下游可隔离）；权威录制/本人不加。
- SkillMonitor 侧车 v2 加法扩展（不改原 events/v/schema）：`probe_features:["raw_actions_v1","type_loss_annotation_v1"]`、`raw_actions`（真实收发 unitInfo 的 atk/dig 原始载荷、方向、类型缺失与推导标签）、`raw_results`（perfectBlock/perfectBlockRequest 事件）。缺失 type 的角度包标 `CustomAngle` 并注明推导依据，不伪装原始类型。
- 0.72.10 真实双进程 LAN 验证：host raw 含 2 条被接受的客机 dig（含角度），不含被拒首条、无重复；guest raw 3 条合成均带 `brUnverified`；两侧保存录像可实际播放；raw_actions/raw_results 覆盖实发角度/typed 攻击与完美拦网成功事件。
- 原始 `.bin` 角度攻击的类型丢失属游戏端序列化限制（mod 不能恢复原 Normal/Kill）；旧录像缺 dig/旧侧车缺口不可补；仅修复今后录制并为旧数据提供明确可用性边界。

## 0.3.0 — 2026-12-23

- 新增设置项「导出成功后，自动删除本地未锁定的回放」：默认关闭；开启后仅当本次导出（所选或全部）的每局 `.bin`、`.title`、`.skills.json` 全部复制并 SHA-256 校验成功，且整次导出无失败/部分失败，才删除未锁定/未收藏且未在播放的本地回放；同步删侧车与标题并刷新列表/占用。
- 新增设置项「删除全部未锁定回放…」：二次确认（标注数量/约占用、锁定不删），取消不删；确认后删除所有未锁定且未收藏回放及 `.skills.json`/`.title`，保留锁定/收藏/正在播放，刷新列表/空状态；无锁定回放时全清；不影响已导出副本。
- 修正导出计数/提示：按“局”完整导出 `.bin` 及关联 `.title`/`.skills.json`，提示改为“已导出 N 局回放（共 M 个文件：X 个 .bin、Y 个 .skills.json、Z 个 .title）”，不再把附属文件叫“回放”；忽略无主侧车。
- 保存上限仍按游戏回放目录里的 `.bin` 局数（含训练录像）计算；默认 20，锁定/收藏受保护可超上限。旧导出目录不会自动清理，因此目录中可能留有以前导出的副本。
- 保留 0.2.10 的回放暂停、完美拦网描边残留修复及 0.2.9 的 dig 自录逻辑。

## 0.2.10 — 2026-12-22

- 修复回放中点回放栏暂停无效：不再在播放期间每帧清掉原生 `Game.is_stop`/时间尺度；暂停/继续在 1.0x 与非 1x 倍速下均生效。
- 修复 0.72.10 完美拦网（`perfectBlock`/`perfect_outline`/`PerfectLine`）描边残留：在开播/暂停/seek/切倍速/停止/自然结束/退出时清理，并为冻结或丢失的 Tween 增加 0.7 秒回收兜底。
- 0.72.10 隔离运行时实测通过；不改变录制格式与网络。

## 0.2.9 — 2026-12-22

- 修复在线主机/客机录制者本人无 `dig`：录制期每 2 帧轻量重绑本地球员；权威主机由 `on_player_dig` 自录，非权威客机从发出的 `to_host` 提取本人 dig 自录；±8 帧去重。

## 0.2.8 — 2026-12-21

- 首次加入本人 `dig` 本地自录与回显去重（开局单次绑定存在时机问题，由 0.2.9 修正）。

## 0.2.7 — 2026-12-20

- 修复服务器托管房“非权威房主”回放只录到自己 `team` 包、无球/无比分：改为录权威下发的广播。

## 0.2.6 — 2026-12-20

- 回放开始时额外强制恢复 `Engine.time_scale`，保留每帧非正时间尺度守卫。

## 0.2.5 — 2026-12-20

- 局间超过 90 帧（1.5 秒）的空帧压缩到 24 帧（0.4 秒）；新增回放名字时间线兜底。

## 0.2.4 — 2026-12-18

- 修复 0.70.3/0.70.4 回放残留暂停/时间尺度导致球停、比分不动。

## 0.2.3 — 2026-12-18

- 隐藏比赛技巧数据采集与 `.skills.json` 侧车；0.2.2 大回放内存与统计优化。
