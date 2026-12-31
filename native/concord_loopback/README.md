# concord 内嵌内核（替换 sing-box）

本目录是 `native/singbox_loopback`（Go + `libpurelive_singbox.so`，`pl_box_*` ABI）的
对照物：把内核换成 [concord](https://github.com/concord-net/concord)。

## 两者差在哪

| | sing-box（现状） | concord（本分支） |
|---|---|---|
| 库 | `libpurelive_singbox.so`（Go c-shared，43.9 MB/ABI） | `libconcord.so`（Rust，官方只有桌面产物，Android 需自编） |
| 启动 | `pl_box_start(jsonConfig)`，配置是 sing-box JSON | `concord_start()` + JSON-RPC 会话：`core.hello` → `core.init` → `config.apply(path)` → `engine.start` |
| 配置 | `SingBoxConfigBuilder`（223 行） | `ConcordProfileBuilder`（Clash profile yaml） |
| 控制面 | `experimental.clash_api` | profile 里的 `external-controller` + `secret` |
| 分桶 | 每桶一个 `mixed` inbound + `sel-<bucket>` selector | 每桶一个 `listeners[]: type: mixed` + `proxy: sel-<bucket>`（concord 的 listener 自带 `proxy:`，不需要 `IN-NAME` 规则） |
| Dart 侧 | `embedded_singbox.dart`（`_Bindings` + `EmbeddedSingleBoxController`） | `embedded_concord.dart`（`_Bindings` + `_ConcordSession`） |

两条路径共同实现 `apps/pure_live/lib/platform/embedded_proxy_core.dart` 的
`EmbeddedProxyCore`；`ProxySubscriptionHost._resolveEmbeddedCore()` 在
`libconcord.so` 存在时选 concord，否则退回 sing-box（默认行为与今天一致）。

## 构建

```bash
git clone https://github.com/concord-net/concord
export CONCORD_SRC=$PWD/concord
cargo install cargo-ndk
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
native/concord_loopback/build_android.sh
```

产物直接落到 `apps/pure_live/android/app/src/main/jniLibs/<abi>/libconcord.so`。

## 尚未验证的部分（重要）

1. **没有官方 Android 产物**：release 只有 macOS/Linux/Windows 可执行文件，Android 必须自己编。
2. **ABI 假设**：本分支按 concord `crates/ffi` 的文档实现（`concord_start` /
   `concord_init_dart_api` / `concord_open` / `concord_send` / `concord_close`，帧是
   整个 JSON-RPC 消息，`Uint8List` 到 Dart `ReceivePort`）。`concord_start` 的线程钩子
   传 `null`（Dart 侧不需要 attach JVM 线程），返回值按 `void` 处理——这两点必须拿真库
   核对导出符号与签名。
3. **协议号**：`core.hello` 发的是 `{min:1, max:1}`（取自 `schema/api.json` 的 `version`）。
4. **真机**：没有用真机/真订阅验证过连接、分桶切换、测速与解锁检测。
5. **体积**：`libconcord.so` 与 `libpurelive_singbox.so` 同时存在会两份都进包；确认
   concord 可用后应删掉 sing-box 的 so 与 `native/singbox_loopback`。

## 桌面

concord 桌面版是**可执行文件**，走的是「宿主监听 → core 拨号 → stdin 传 32 位 hex token →
length-prefixed JSON-RPC」的进程模式，不是 in-process 库。要换桌面路径，得照
`.agents/embedding.md` 的 As A Process 实现一个 sidecar，本分支未包含。
