# purelive_concord

`libpurelive_concord.so`：把 Concord 内核（[concord-net/concord](https://github.com/concord-net/concord)）
原样编进 App，只加一层 `pl_concord_*` 前缀的 C 出口。目录形态照 `native/purelive_tinyasr`：

```
Cargo.toml / Cargo.lock     锁 tag v0.1.1+3，Cargo.lock 再锁到精确 commit
include/purelive_concord.h  C ABI 契约（Dart 侧的 lookup 必须与它逐条一致）
src/lib.rs                  说明：上游 concord-android + concord-ffi 的重新导出
src/purelive_ffi.rs         pl_concord_* 包装，外加 ABI 版本与头文件一致性单测
build_android.sh            三套 ABI（可传 abi 参数，只编其中一个）
build_linux.sh              桌面临时验证用
build_macos.sh              两架构 lipo 成 universal dylib
build_windows.ps1           MSVC，产物落 build/
```

## 产物去哪

- Android：`apps/pure_live/android/app/src/main/jniLibs/<abi>/libpurelive_concord.so`。
  和 tinyasr、llama 一样**二进制不入库**，由 `my-test-build` 的 `build-android` 每个 ABI job
  在缺库时现编，并把 `native/purelive_concord/target` 与那份 `.so` 按 ABI 缓存。
- 桌面：`native/purelive_concord/build/`。

## ABI

`include/purelive_concord.h` 是唯一契约，导出 8 个符号：

| 符号 | 说明 |
|---|---|
| `pl_concord_abi_version` | 返回 1，头文件里的 `PL_CONCORD_ABI_VERSION` |
| `pl_concord_start` | 每进程一次，返回 0 表示内核已跑起来，-1 表示起不来 |
| `pl_concord_set_platform_host` | `VpnService` 回调；本项目只走 loopback，传 NULL |
| `pl_concord_init_dart_api` | `Dart_InitializeApiDL`，0 成功 |
| `pl_concord_open` / `pl_concord_send` / `pl_concord_close` | JSON-RPC 2.0 会话；帧是整条 JSON 字节 |
| `pl_concord_adopt_fd` | `tun.start` 的 `inherited` 句柄来源；不用 TUN 时不需要 |

会话流程（见 `apps/pure_live/lib/platform/embedded_concord.dart`）：
`core.hello{protocol:{min:1,max:1},client}` → `core.init{home,sdkInt}` →
`config.apply{source:{whole:{path}}}` → `engine.start{systemProxy:null}`。

## 许可证

本 crate 与上游 Concord 同为 GPL-3.0 系，随主仓以 AGPL-3.0 分发；见 `THIRD_PARTY_NOTICE.md`。
