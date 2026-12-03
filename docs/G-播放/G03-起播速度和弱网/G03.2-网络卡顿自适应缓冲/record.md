# G03.2 网络卡顿自适应缓冲：记录

## 方案

- 策略放在 `packages/live_player/lib/src/buffer_budget.dart`（`BufferBudgetPolicy`，引擎无关，mpv 以后可复用）；执行放在 `fvp_engine.dart` 的 `applyBufferBudget`。
- 一次下发两样东西：`player.setBufferRange(min, max, drop)` 和 `player.buffer.size`。只改时长不改字节上限等于白加（1MB 在 4Mbps 下只够约 2s）。
- 阶梯：基准 2s → 4s（直播上限）→ 8s（点播上限）；起播 min 固定 1s，不随档位变。基准从最初试过的 800ms 抬到 2s：800ms 在弱网上几秒就卡一次，读起来是“播一下卡一下”，而且抬上限也来不及（一次卡顿还没结束就已经掉帧）。
- 证据：单次缓冲 ≥1s 记一次卡顿；一次 ≥4s 或 60s 内两次即升一档；两次升档间隔 ≥10s。
- 否决：`medianOf(bitRates)`（窗口 5）低于流码率 0.8 时不升档。
- 回落：连续 90s 没有缓冲事件降一档；新源、换线 `reset()`。

## 结果

- `flutter test test/buffer_budget_test.dart`：17 条全过。
- `dart analyze` 在本包的告警数与改动前一致（13 条既有 info）。

## 第二轮（同一条策略的接线修正）

1. 带宽否决原来只靠 `readStats()` 采样，面板没打开时样本为空，否决形同虚设；改为在 250ms 的 ticker 里采样，`readStats` 只读中位数。
2. 起播时的字节上限按默认 4Mbps 估算，高码率流实际只装得下约 1s；在 `loaded` 状态（探测出真实码率）重下一次同样的档位，让 2s 真的装得下。
3. 首次出帧之前的缓冲是“打开慢”，不是“卡顿”；加 `hasFrame` 门槛，避免弱网首次打开就抬档。
4. `applyBufferBudget` 把 libmdk 拒绝属性的情况打进日志，不再静默。

## 第三轮（按使用反馈补的三点）

1. 碎片式抽动：`stallWindow` 内的卡顿时长会累加，累计 ≥3s 也升一档（原来只有单次 ≥1s 才算，0.5s 卡十几次等于没看见）。
2. 直播上限从 4s 提到 5s（阶梯变成 2s → 4s → 5s → 8s，点播才到 8s）。
3. 换线、换清晰度、紧接的下一个房间不再从基准重来：上一路稳定到的档位通过 `BufferBudgetPolicy(initialLevel:)` 带过去，条件是距上次打开 ≤45s 且直播/点播同类；更久之后或跨类型仍从基准开始。

## 第四轮（代码审查修正）

1. 卡顿进行中不再回落：`noteHealthy` 原来不看 `ins.buffering`，一次超过 90s 的长卡会被当成“安静”，在正需要缓冲时把上限降下去；现在只有不在缓冲时才允许回落。
2. 纯音频不再永远不计数：`hasFrame` 只看 `decoder.video`，纯音频源永远没有这个事件；改成 `hasFrame || audioOnly`。
3. 带宽否决的数值来源：卡顿期间读速采样为 0 且窗口会被清空，正好在最需要判断时没有中位数；新增 `lastReadRate` 保留最后一次可测中位数，否决用它兜底。
4. 载入时的档位：构建播放器时 `configure()` 一律按直播算，录播继承到 8s 档会被直播上限截成 5s（到 `loaded` 才纠正）；`configure(live:)` 现在按 `media.onDemand` 传。
5. 字节上限把音频码率算进去；`bandwidthLimited` 时打一行日志，弱网现场能看出“是链路不够，不是策略没生效”。

## 第五轮（采样频率）

读速采样从 4Hz 降到 2Hz（ticker 每两次采样一次，ticker 本身仍是 250ms 输出位置）：`mediaInfo` 每次读取都要跨 FFI 组列表，4Hz 没有收益；否决判断用 5 个样本的中位数，2Hz 下窗口约 2.5s，比原来 1.25s 更稳。`_startTicker` 把计数清零，新源第一个 tick 就采一次。
