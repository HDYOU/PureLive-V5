# G03.2 网络卡顿自适应缓冲：任务书

## 背景

- 来源：用户 2026-11-29 的提问——fvp 引擎每次网络加载卡顿都延长缓冲（1s → 3s → 5s 这样一直往上加）是不是好方案。
- 现状：`packages/live_player/lib/src/fvp_engine.dart` 的 `_PlayerInstance.configure()` 在建 player 时一次写死 `player.buffer.duration=800`、`player.buffer.size=1048576`，之后再不变；卡顿了就只靠会话层的重连、换线恢复。
- 问题：缓冲时长单调递增会把直播延迟越拖越大，而且缓冲撑不住真带宽不足的链路；真正需要的是“按证据抬上限、安静了退回来、带宽不够不抬”。

## 目标和验收

1. 缓冲上限按卡顿证据抬升，起播阈值不动（起播不受影响）。
2. 直播抬升有上限（4s），超出部分用 `drop` 回收延迟；点播可到 8s，不丢包。
3. 实测吞吐低于流码率 0.8 时不抬升，记录 `bandwidthLimited`，由既有换线/降清晰度处理。
4. 连续 90s 无卡顿逐档回落；新源、换线回到基准。
5. 纯逻辑有单测（`packages/live_player/test/buffer_budget_test.dart`），门禁通过。
