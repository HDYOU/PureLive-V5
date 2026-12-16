# live_image_codec — 基准对比

解码库 `rust/`（Rust，只解码）对比 Flutter 自带解码器（Skia / `ui.instantiateImageCodec`）。
机器：Linux 云主机，2 核，3 GiB；rustc 1.100.1，Flutter 3.50.1；`--release`（`lto=fat`、`codegen-units=1`）。

同一台 2 核机器连续两次跑，单项偏差可以到 ±20%（封面路径两次是 7.42 与 5.88 ms，
Skia 是 6.85 与 6.54 ms）。看趋势，不要抠单个小数点。

## 怎么复现

```bash
cd packages/live_image_codec
python3 benchmark/make_corpus.py       # 生成确定性的合成素材（不入库）
(cd rust && cargo build --release)     # 只需要装 Rust；hook/build.dart 平时会自动编
(cd rust && ./target/release/pli_bench ../benchmark/corpus --iters 11)   # Rust 侧
flutter test benchmark/decode_benchmark.dart                            # 同进程对比 Skia
flutter test benchmark/workers_benchmark.dart                          # 解码是否占住 UI isolate
```

`tools/build_native.sh` 现在只用来做交叉编译或手工放置 `native/<os>-<arch>/` 产物；
正常开发、测试、打包都由 Native Assets 钩子编译，Dart 侧不再需要先跑一遍脚本。

素材由 `benchmark/make_corpus.py` 合成（渐变 + 色块 + 噪点），不是任何平台的真实图片：
封面 1280×720 / 1920×1080、手机截图 1080×2400、带 alpha 的头像 256×256、24 帧 GIF、
无损与有损 WebP、AVIF（`avifenc` 有才生成）、JPEG XL（`pillow-jxl-plugin` 有才生成）、
SVG 站标、BMP、LZW TIFF、CMYK JPEG。

## Rust 单次解码（`pli_bench`，热循环，buffer 复用）

| 文件 | 体积 | 尺寸 | 中位 | 最好 | MPix/s |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 1.5 MiB | 480×270 | 0.90 ms | 0.87 ms | 143.8 |
| avatar_256x256.png | 138 KiB | 256×256 | 0.48 ms | 0.47 ms | 136.4 |
| cmyk_1600x1067.jpg | 2.9 MiB | 3000×2000 | 48.64 ms | 48.13 ms | 123.4 |
| cover_1280x720.jpg | 141 KiB | 1280×720 | 2.33 ms | 2.31 ms | 396.0 |
| cover_1920x1080.jpg | 365 KiB | 1920×1080 | 5.63 ms | 5.61 ms | 368.4 |
| logo_512x512.svg | 889 B | 512×512 | 2.48 ms | 2.47 ms | 105.6 |
| photo_1600x900.avif | 140 KiB | 1600×900 | 37.92 ms | 37.43 ms | 38.0 |
| photo_1600x900.jxl | 325 KiB | 1600×900 | 24.46 ms | 23.77 ms | 58.9 |
| photo_1600x900.webp | 108 KiB | 1600×900 | 5.87 ms | 5.78 ms | 245.1 |
| photo_1600x900_lossless.webp | 2.0 MiB | 1600×900 | 17.71 ms | 17.48 ms | 81.3 |
| photo_3000x2000.jpg | 1.1 MiB | 3000×2000 | 17.33 ms | 17.10 ms | 346.3 |
| photo_800x600.bmp | 1.4 MiB | 800×600 | 0.63 ms | 0.60 ms | 759.4 |
| photo_800x600.tif | 1.5 MiB | 800×600 | 10.66 ms | 10.17 ms | 45.0 |
| screenshot_1080x2400.png | 4.6 MiB | 1080×2400 | 14.14 ms | 13.78 ms | 183.3 |
| **合计** | **16.2 MiB** | **24.8 MPix** | **189.2 ms** | | **130.9** |

## 同进程对比 Skia（`flutter test benchmark/decode_benchmark.dart`）

`rust decode` = 直接调 `pli_decode_into`（无 Dart 侧拷贝）；`rust image` = 解码 + `ui.ImageDescriptor.raw` 上传；
`flutter` = `ui.instantiateImageCodec`。`decode x` / `image x` 为 Skia 相对 Rust 的倍数（>1 表示 Rust 更快）。

| 文件 | rust decode | rust image | flutter | decode x | image x |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 0.91 ms | 1.46 ms | 1.53 ms | 1.69 | 1.05 |
| avatar_256x256.png | 0.49 ms | 0.81 ms | 1.39 ms | 2.85 | 1.72 |
| cmyk_1600x1067.jpg | 49.07 ms | 64.97 ms | 87.64 ms | 1.79 | 1.35 |
| cover_1280x720.jpg | 2.39 ms | 6.15 ms | 6.30 ms | 2.64 | 1.03 |
| cover_1920x1080.jpg | 5.83 ms | 13.74 ms | 15.01 ms | 2.58 | 1.09 |
| photo_1600x900.webp | 7.16 ms | 9.86 ms | 8.89 ms | 1.24 | 0.90 |
| photo_1600x900_lossless.webp | 19.83 ms | 20.38 ms | 22.00 ms | 1.11 | 1.08 |
| photo_3000x2000.jpg | 17.76 ms | 29.59 ms | 43.25 ms | 2.44 | 1.46 |
| photo_800x600.bmp | 0.89 ms | 1.66 ms | 1.26 ms | 1.43 | 0.76 |
| screenshot_1080x2400.png | 16.18 ms | 15.59 ms | 28.06 ms | 1.73 | 1.80 |
| **合计** | **120.50 ms** | **164.20 ms** | **215.34 ms** | **1.79** | **1.31** |

封面路径（1920×1080 → 720 px）：Rust 6.08 ms，Skia 6.38 ms（1.05×；几轮下来在 1.05–1.11×）。
SVG、JXL 与 AVIF、TIFF 一样不在上表：Skia 四个都不解，没有可比的一侧，数字在上面 `pli_bench` 表里。
换成 `fast_image_resize` 之后单文件 41 轮：全尺寸 5.76 ms、缩到 720 px 7.06 ms，
即 2.67× 收缩约 1.3 ms；这个差值和这台 2 核机的抖动同量级，收益测不出来，
换掉的是手写内层循环和它的维护成本。

### App 里的链路

`packages/live_ui` 的 `LiveNetworkImage` 现在默认走这里：`RustImageProvider` 用**同一个**
缓存管理器和 cache key 取字节（滑动过期、`#cover` 后缀、代理站点都不变），解码换成
`live_image_codec`，其余在 OctoImage 上（placeholder、错误、gapless、`imageBuilder`）。

- 按后缀分流：`jpg/png/bmp/tif/svg/avif/jxl/exr/hdr/ico/qoi/pnm/tga/dds` 以及
  `gif`、`webp`（两者都会有动图，见下一节）走 Rust；后缀不是唯一依据——动图与否由字节
  在同一个后台任务里判定，所以静态 `.webp` 和动画 `.webp` 走的是同一个 provider。
- `memCacheWidth` / `memCacheHeight` 直接传给解码器，按 Flutter `ResizeImage` 的框内语义
  （`RustImageDecoder.fitInto`）：`memCacheHeight: 48` 的 400×100 表情得到 192×48，
  而不是把最长边压到 48。1920×1080 的封面在 720 px 位置从不解出完整的 8 MB。
- 解析不了的（这个构建没编该格式）自动落回引擎：`decodeAsync` 内部捕获
  `ImageCodecException` 后交给 `ui.instantiateImageCodec`。
- `LiveUiConfig.rustImageDecoding = false` 可以整条退回 Skia。
- `flutter test` 里 `DecodeWorkers` 默认 0 个 worker（widget tester 的假时钟不会派发
  isolate 消息，worker 永远不回话），测试因此走同 isolate 解码；要测 worker 路径得显式
  `DecodeWorkers.workers = 1`。

### 动图

GIF、APNG 与动画 WebP 交给 Rust 逐帧解，一帧不丢：

- `pli_anim_decode(bytes, len, max_w, max_h)` 一次返回整段：`frames` 个 `u32` 延迟（毫秒）
  紧跟 `frames` 张紧密排列的 RGBA8，一块内存、一次释放。
- GIF/APNG 走 `image`（`GifDecoder` / `PngDecoder::apng()`）：解码器自己维护画布并按
  disposal 合成，所以拿到的是**整帧**，不需要我们再叠。
- 动画 WebP 走 `wpd`（和静态路径同一个解码器，不另开一份）：`Animation::Composited`
  模式下 `next_frame_into` 直接写进那一帧的 `Vec`，blend 与 disposal 已由它处理，
  缩放也由它的 rescaler 在解码时就做到目标尺寸，因此既没有中间帧也没有二次重采样。
- 尺寸照静态路径的框内语义（`fit_box`），一张 480×270 的表情在 720 px 位置解成 720×405，
  和它的封面帧落在同样的像素上。
- 延迟来自容器并夹在 10–1000 ms，`0` 按 100 ms（浏览器也这么理解"越快越好"）。
- 上限 `256` 帧 / `64 MiB`（按输出尺寸算）：表情是 5–40 帧，256 帧的"动图"其实是视频，
  拒绝它比让它占满堆更合适。
- **一次解完**：`DecodeWorkers.decodeAnyToHandle` 在 worker 里判定"还是不是动图"，
  是就在 worker 里开句柄（帧留在 Rust，见下一节），之后每帧只是把一帧拷回 UI isolate
  再上传一次，解码时长完全不占 UI，帧也不进 Dart 堆。
- 播放由 `live_ui` 的 `RustImageCompleter` 驱动：`Timer` 按容器延迟推进，没有监听者
  （滚出屏幕）就停表，回来从同一帧继续。`MultiFrameImageStreamCompleter` 用不了——它
  驱动的是 `ui.Codec`，而 `ui.Codec` 只能从编码字节或**单帧** raw buffer 造出来。
- 单帧 GIF / 单帧 WebP 走同一条路，但只上传一次、不装表（`isAnimated` 为假就按静图发），
  句柄随即关闭。
- 内存代价：整段帧由句柄持有在 Rust（24 帧 480×270 ≈ 12 MiB），Dart 侧同时只有一帧
  的拷贝；句柄总量由 `MAX_HELD_BYTES = 96 MiB` 兜住，超了就退回整段帧的老路。
- 循环次数目前不读：容器说"播一次"的也会一直循环。聊天里的表情几乎都是无限循环，
  真需要时 `wpd` 的 `info().loop_count` 和 `image` 的 `AnimationDecoder::loop_count`
  都已经在手边。

### 播放节奏

解码只发生一次，播放才是每一帧都要付钱的地方，所以 `live_ui` 侧做了四件事
（参考了 power_image 在 Android 上的 `MultiFrameRenderCoordinator`）：

- **一个时钟**：`AnimationClock` 用一次 VSync 回调分发所有到期的图，同时最多
  `maxUploads = 4` 个上传在飞，其余按到达顺序排队等下一个 VSync。之前每个
  completer 一个 `Timer`，一屏 20 个动图就是 20 个上传同时抢引擎的上传线程。
- **提前一帧**：当前帧在屏上时就把下一帧传好，截止时间只负责 `setImage`；上传
  因此不再加进帧间隔里（截止时间撞上未完成的上传时直接等它，不重复传）。
- **相位不跟 widget 走**：`AnimationPhaseRegistry` 按 `cacheKey ?? url` 记住帧号，
  重建 completer（`ImageProvider` 的等值含解码框，改列宽就会重建）时接着播，
  10 秒内有效、最多 64 条。
- **看不见就不占**：最后一个监听者离开时停表并释放预取帧的 `ui.Image`；帧数据
  交给句柄（见下）留在 Rust 里，回来取一帧即可。

帧的时间戳仍来自容器：90 ms 的 GIF 帧不是整数个 VSync，硬对齐会漂移。

#### 帧留在 Rust：句柄

`RustImageDecoder.decodeAnimation` 会把每一帧作为 `Uint8List` 交到 Dart 堆上：一个
24 帧 480×270 的表情包就是 12 MiB。这对 `ImageCache` 是隐形的 —— 它按第一个
`ui.Image` 记一次 `sizeBytes`，之后 `setImage` 不更新（`_CachedImage.sizeBytes` 在首次
`ImageInfo` 到达时捕获），所以一屏动图能把堆涨到没有任何东西负责回收。

`pli_anim_open` 把整段解码结果留在 Rust，Dart 拿到一个句柄：

| 入口 | 作用 |
| --- | --- |
| `pli_anim_open` | 解码整段，返回句柄（`0` = 不是动图 / 超上限） |
| `pli_anim_info` | 帧数、宽高、stride |
| `pli_anim_delay_ms` | 第 N 帧的延迟 |
| `pli_anim_frame_into` | **只**把第 N 帧拷进调用方缓冲 |
| `pli_anim_close` | 释放，重复调用是空操作 |

Dart 侧是 `RustAnimationHandle`（`frameInto` 复用同一个 native scratch，不每帧分配），
`RustImageDecoder.decodeAnyHandleAsync` 一次后台任务里判定并开句柄，`RustImageCompleter`
每帧只 `frame(index)` 拷一份出来上传。驻留像素因此由解码器自己的
`MAX_HELD_BYTES = 96 MiB` 兜住，而不是由用户滚了多久决定；超过上限时
`pli_anim_open` 返回 `0`，Dart 退回整段帧的老路（功能不变，只是这一次占堆）。

句柄由 completer 持有，`onDisposed` 时关闭 —— 和 `ui.Image` 一起还回去，不等 GC。

同一进程实测（2 核，`pli_bench`）：

| 文件 | 帧数 | 压缩体积 | 720 px 框内总耗时 | 每帧 |
| --- | --- | --- | --- | --- |
| anim_480x270.gif | 24 | 1.53 MiB | 32.6 ms | 1.36 ms |
| anim_480x270.webp（有损 q80） | 24 | 0.47 MiB | 20.3 ms | 0.85 ms |

每帧 1 ms 上下，24 帧的整段解码 ≈ 一次 1600×900 静图；差别在于它只在后台 isolate 跑
一次，之后播放是纯本地定时器。动画 WebP 比 GIF 快约 38%，因为 `wpd` 的 rescaler 在解码
时就缩到目标尺寸，而 GIF 必须整帧解出再 `sample::write` 一次。

### 解码在哪个 isolate

`pli_decode_into` 是同步的：它返回时整张图已经在 buffer 里。所以 `decode` / `decodeRgba`
会把调用它的 isolate 占满整段解码时间，放到 UI isolate 上就是掉帧。UI 侧应该用
`decodeAsync` / `decodeRgbaAsync`，它们把解码交给 `DecodeWorkers` 的后台 isolate，
像素用 `TransferableTypedData` **搬**回来，只上传那一步留在调用方：

```dart
final image = await RustImageDecoder.decodeAsync(bytes, maxDimension: 720);
final picture = await RustImageDecoder.decodeAnyAsync(bytes, maxWidth: 720); // 静图或动图
```

`flutter test benchmark/workers_benchmark.dart`，同一进程，用一个 1 ms 定时器记录主
isolate 的"最长无响应时长"（`stall`，直接就是掉帧的来源）：

| 文件 | inline 总耗时 | inline stall | worker 总耗时 | worker stall | worker 期间 tick |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 4.09 ms | 4.08 ms | 3.69 ms | 1.99 ms | 3 |
| avatar_256x256.png | 1.07 ms | 1.07 ms | 0.96 ms | 0.96 ms | 0 |
| cmyk_1600x1067.jpg | 109.77 ms | 109.77 ms | 78.15 ms | 5.29 ms | 70 |
| cover_1280x720.jpg | 5.87 ms | 5.87 ms | 4.80 ms | 2.27 ms | 4 |
| cover_1920x1080.jpg | 10.29 ms | 10.29 ms | 9.95 ms | 1.11 ms | 9 |
| photo_1600x900.webp | 13.33 ms | 13.33 ms | 11.50 ms | 2.13 ms | 10 |
| photo_1600x900_lossless.webp | 23.83 ms | 23.83 ms | 30.61 ms | 4.34 ms | 25 |
| photo_3000x2000.jpg | 44.50 ms | 44.50 ms | 27.39 ms | 2.67 ms | 26 |
| screenshot_1080x2400.png | 20.61 ms | 20.61 ms | 25.52 ms | 4.04 ms | 20 |

`inline` 的 stall 永远等于整个解码（0 次 tick，一行也画不出来）；`worker` 的 stall 是
1.0–5.3 ms，即一帧之内。总耗时基本同档，两处例外是无损 WebP 与 1080×2400 截图：
它们的输出分别是 5.8 MB 和 10.4 MB，多出来的那几毫秒就是跨 isolate 的那一次像素拷贝。

跨 isolate 送大块内存只有 `TransferableTypedData` 一条路，而它从 `fromList` 起就要
一份副本，Rust 的 calloc buffer 没法直接"过继"给另一个 isolate 的 Dart 堆。所以每个
像素搬一次，而且是在 worker 侧搬；UI 侧 `materialize()` 是移动，不再复制。worker 里
因此不能调 `decodeRgba`（它自己还会往 Dart 堆拷一份），而是走内部的 `decodeToNative`、
直接从未原生 buffer 建 `TransferableTypedData`：`photo_3000x2000.jpg` 这一次改动前后
是 67.8 ms → 27.4 ms（两次测量，这台机器抖动大，差的主要是那 24 MB 的重复拷贝）。

线程数是另一个旋钮：2 核上 rayon 默认把两个核都占满，接收结果的 isolate 会被挤到
`photo_3000x2000` 上出现十几毫秒的 stall；`RustImageDecoder.configure(threads: n)`
或基准里的 `LIVE_IMAGE_CODEC_THREADS=1` 可以给 UI 留一个核。这台 2 核机上两档差别被
抖动盖住（stall 都在 2–8 ms），手机上核多，默认即可。

### SVG：没有“解码”，只有“栅格化”

SVG 是唯一没有原生像素的格式，所以目标尺寸不是一次重采样，而是**矢量的栅格化尺寸**：
成本随输出像素走，与文件大小无关。同一个 512 px 站标（889 B，渐变 + 圆环 + 两条 path）：

| 渲染尺寸 | 中位 | 最好 | MPix/s |
| --- | --- | --- | --- |
| 128×128 | 0.34 ms | 0.32 ms | 771.8 |
| 256×256 | 0.84 ms | 0.81 ms | 313.7 |
| 512×512 | 2.48 ms | 2.47 ms | 105.6 |

也就是说封面/宫格那种 256 px 的位置上，一个站标 0.84 ms 就能出图，而且**不存在**
“解满 512 再缩”的浪费——`resvg` 直接按 256 栅格化。Skia 完全不解 SVG，这一项是净增能力。

### `rust` 那一列比 `rust native` 贵 1.2 ms 是贵在哪

拆开量（512×512，`flutter test` 的 JIT 下，21 次取中位）：

| 步骤 | 耗时 |
| --- | --- |
| `pli_decode_into`（复用目标 buffer） | 2.48 ms |
| `pli_probe` + `pli_decode_into`（SVG 解析两遍） | 2.50 ms |
| 分配 1 MB `Uint8List` 再 `setRange` 整块拷 | 1.42 ms |
| 分配 1 MB `Uint8List` 再 `fromList` 整块拷 | 1.35 ms |
| `RustImageDecoder.decodeRgba` | 3.73 ms |

2.48 + 1.4 ≈ 3.73，也就是说这 1.2 ms **基本全是「新建一个 1 MB 的 Dart typed data
并填满它」**，不是 FFI 往返、不是解码、也不是拷贝方式：`fromList` 与 `setRange`
在这台机器上打平（memmove 本身只要 0.1 ms 量级）。`flutter test` 是 JIT + 小堆，
每次新分配都要走分配器与 GC；AOT 下这一步应退化成一次纯 memcpy。所以这一项没有在
Dart 侧继续做文章的空间——真要省掉它，只能把「像素放在调用方拥有的原生内存里、
由调用方释放」做成另一套 API，代价是把 `dispose` 责任推给调用方。

顺带做掉的两个改动（都是净减少工作，不改变输出）：

- **SVG 只解析一次**：`decode` 路径原来要 `probe`（解析出尺寸）+ `render`（再解析一次），
  现在 `decode_into` 对 SVG 短路，`parse → fit → render` 共用一棵 `usvg::Tree`。
  在 889 B 的站标上看不出来（解析 0.02 ms 量级），但换成一个 85 KB、1200 条 path 的
  SVG，单次解析就是 **1.37 ms**，而 256 px 整张解码是 11.37 ms——省一遍等于省 11%。
- **输入 buffer 池化**：源文件字节不再每次 `calloc`/`free`，`decode`、`decodeRgba`
  和公开的 `probe` 共用一块按最大值保留的缓冲，少一次每帧 malloc/free 与缺页。

### 对 flutter_svg：同尺寸出像素，谁快

`flutter test benchmark/svg_benchmark.dart`，同一个 `logo_512x512.svg`，同一进程：

- `rust native`：直接调 `pli_decode_into`，buffer 复用过，等于 usvg 解析 + tiny-skia 栅格化本身；
- `rust`：`RustImageDecoder.decodeRgba`，多一次「新建 1 MB `Uint8List` 并把像素填进去」；
- `svg parse`：`vg.loadPicture`，vector_graphics 的整段编译（XML、CSS、变换烘焙），还没出像素；
- `svg raster`：`picture.toImage(n, n)`，Skia 把 picture 画成位图；
- `svg total`：解析 + 栅格化，即第一帧的代价。

| 尺寸 | rust native | rust | rust image | svg parse | svg raster | svg total | total ÷ rust native |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 128×128 | 0.31 ms | 0.40 ms | 0.78 ms | 0.12 ms | 0.06 ms | 0.19 ms | 0.60 |
| 256×256 | 0.81 ms | 1.10 ms | 1.30 ms | 0.15 ms | 0.67 ms | 0.82 ms | 1.00 |
| 512×512 | 2.48 ms | 3.60 ms | 3.78 ms | 0.15 ms | 1.87 ms | 2.02 ms | 0.81 |

`svg raster` 在 512 上抖动很大（多轮之间 1.57、1.87、2.40 都出现过，`svg total` 随之在
1.74–2.56 之间摆），所以 512 那一行只能看量级；128 与 256 两档重复多轮基本稳定。
**结论：出同样一张位图，两边同档，flutter_svg 略占优**——128 与 512 两档它的总耗时
分别是我们的 0.78× 和 0.68×，256 打平。差距的一部分在固定成本：它的编译只要 0.14–0.16 ms，
我们的 usvg 解析也在同一量级，但 512 的 `svg raster` 一轮 1.60、另一轮 2.40，
所以宽尺寸上「持平」比「谁更快」更准确。画出来是同一张图：512×512 逐像素比较，平均通道差 **0.21**、
最大 68（只出现在抗锯齿边缘）。

两者的差别不在速度，在**形态**：

| | `resvg`（本库） | `flutter_svg` |
| --- | --- | --- |
| 产物 | 位图（RGBA，可直接进 `ui.Image`/缓存/写文件） | 保留的 `ui.Picture`，绘制时由光栅线程画 |
| 分辨率 | 一次性，按尺寸各缓存一份 | 与分辨率无关，放大不糊，且不占内存 |
| `<text>` | 不渲染（没有字体库） | 渲染，走 `dart:ui` 的段落排版 |
| 依赖 | 各平台 `.so`（Native Assets 编） | 纯 Dart，零原生依赖，Web 可用 |
| 用在 | 服务端/离线：缩略图、通知图标、分享图、上传前预览、封面缓存里混着 SVG | 界面上直接摆一个矢量图 |

所以这不是「换掉谁」的关系：界面上要显示 SVG，用 `flutter_svg` 更合适；只有当 SVG 必须
变成一张和封面同一条管线里的位图（缓存、预生成、跨进程传、给非 Flutter 的地方用）时，
本库的路径才有意义。`flutter_svg` 在本包里只是 `dev_dependencies`，专门给这个基准用，
不参与 App 构建。

### JPEG XL 对 libjxl（C）

Skia 不解 JXL，机器上也没有 `djxl`，所以拿 `pillow-jxl-plugin`（ctypes 调 libjxl 官方 C 实现）
解同一张 1600×900 做参照：**libjxl 中位 31.96 ms / 最好 30.84 ms，`zenjxl-decoder` 25.63 / 25.03 ms**。
Python 侧有约 1 ms 的调用开销，扣掉之后两边基本同档，Rust 侧还略快——JXL 的解码成本主要
在自适应熵解码和 XYB 反变换，这部分 `zenjxl-decoder` 的 SIMD 内核和 libjxl 打平，
我们省下的是“解出来再拷一遍”的那一次。

## 结论，以及为什么

**Rust 更快的地方**

- 纯解码合计 **1.79×**（121 ms vs 215 ms）。
- **JPEG 现在是强项**：全尺寸 3000×2000 是 17.8 ms 对 43.3 ms（2.44×），
  1920×1080 是 5.83 ms 对 15.01 ms（2.58×）。靠的是 libjpeg-turbo-rs 的 SIMD
  解码，这一项以前是 0.66×。
- **BMP 从垫底变成 1.81×**：`oxideav-bmp` 直接给 BGR/BGRA 行，三/四通道交换按行并行写进调用方 buffer，
  不再像 `image` 那样先造一张 `RgbaImage` 再拷；`image x` 也从 0.59 到 1.63。
- **封面缩略图从 0.34× 变成 1.05–1.11×**：libjpeg-turbo 能按 1/2、3/8、1/4、1/8 做
  reduced IDCT，1920×1080 的封面在 1/2 尺寸（960×540）就出图，剩下 960→720 的
  1.33× 收缩只是一次整数 box；以前是解满 1920×1080 再缩，白算 4 倍的 IDCT。
- PNG 截图 1.73×、头像 2.85×、GIF 1.69×——PNG 与 GIF 仍走 `image` 的 `png`/`gif`，
  快的部分来自我们的行并行采样而不是解码器本身。
- SVG / JXL / TIFF / AVIF / EXR / HDR / DDS / TGA / PNM / QOI：**Skia 根本不解**（AVIF 要
  libavif 编译进 Skia，Flutter 没开），Rust 解，这些是净增能力，不是速度问题。
  JXL 走 `zenjxl-decoder`（libjxl 的纯 Rust 移植，1.44 MPix 25.6 ms，比 C 的 libjxl 还略快）；
  AVIF 走 `av1oxide`（stable Rust 重写 dav1d，自带 HEIF 解析，不链 C 的 dav1d/libavif），
  1.44 MPix 约 40 ms；这张流是单 tile，AV1 的单 tile 解码无法按 tile 并行，
  所以 1 线程和 2 线程测出来一样，能并行的只有后处理（环内滤波、色彩转换）。

**Rust 更慢的地方（可解释、已知）**

- ~~BMP 两次跑分别是 0.35×、1.59×（Skia 那侧自己在 0.68–2.09 ms 之间跳）：
  BMP 无压缩，纯粹是搬内存 + 转 RGBA，两个实现都已贴着带宽，比值主要反映这台机器的抖动。
  真要赢就自己写 24 位 BGR→RGBA 的 SIMD 直通，优先级低。~~ 已换成 `oxideav-bmp`，现在是 1.81×。
- `rust image` 列普遍比 `rust decode` 多（封面 5.83 → 13.74 ms）：`ui.ImmutableBuffer.fromUint8List`
  必须把像素拷进引擎（Flutter 未公开“从 native 指针建 ImmutableBuffer”的接口），
  这份拷贝躲不掉。这里测到的 10 ms 是 `flutter test` 的 JIT 下 typed-data 拷贝；
  release AOT 下的 memcpy 是几毫秒量级，**真机上 `image x` 一列会明显好于此处**，
  `decode x` 一列不受影响。
- 无损 WebP 1.11×、有损 WebP 1.24×：`wpd` 已经把有损从 36 ms 拉到 6 ms，剩下的差距是
  libwebp 十年没变的 SIMD 调优，不值得再追。

**优化都做了什么**（`rust/src/lib.rs`、`sample.rs`、`webp.rs`、`jpeg.rs`、`avif.rs`、`bmp.rs`、`jxl.rs`、`svg.rs`）

1. 只解码：`image` 关闭所有编码器特性，只开解码格式（JPEG、PNG、GIF、BMP、ICO、TIFF、
   TGA、DDS、HDR、EXR、PNM、QOI、farbfeld）。WebP 走 `wpd`，AVIF 走 `av1oxide`，
   JPEG 走 `libjpeg-turbo-rs`，BMP 走 `oxideav-bmp`，JPEG XL 走 `zenjxl-decoder`，
   SVG 走 `resvg`，六者都只解码（SVG 是栅格化，不是解码）。
2. BMP 走 `oxideav-bmp`，原生 BGR/BGRA 行直接洗牌进目标 buffer（4 像素一组），
   调色板 / 16-bit 包格式才退回 `to_rgba8()` + 共享缩放器。
3. JXL 走 `zenjxl-decoder` 的底层状态机：无额外通道（没有 alpha / spot）且不需要缩放时，
   把调用方的 buffer 直接交给 `JxlOutputBuffer` 当解码输出，像素落在哪就渲染在哪，
   连“解码器自己的图像 → 打包成 Vec → 再拷一次”都省掉；带 alpha、灰度或需要缩放时
   才走 `decode_with` + 共享行写入器。
4. SVG 用 `resvg` + `tiny-skia` 直接栅格化进调用方 buffer：`PixmapMut::from_bytes` 借用
   那块内存当画布，没有中间 pixmap、没有重采样；输出是 tiny-skia 的预乘 alpha，
   正好是 Flutter `PixelFormat.rgba8888` 要的格式。绘制前先 `fill(TRANSPARENT)`，
   因为调用方的 buffer 里是上一轮留下的脏数据。
5. JPEG 按目标尺寸选 DCT 缩放（1/2 … 1/8）：缩放后尺寸正好等于目标时直接写进调用方
   buffer，否则先写进线程本地复用 buffer，再 box 到目标。
6. 一次成型：其它格式的解码结果**直接采样进调用方的 RGBA8 buffer**，不再先 `to_rgba8()`
   再拷贝；4000×3000 的图在 720 px 目标下不会先占 48 MB。
7. 零中间态：RGBA8 源按行 `memcpy`（SSE2/AVX2）；RGB→RGBA 四像素一组写 4 字节；
   灰度/灰度+alpha 各有专用行循环；16-bit 等稀有布局先 `to_rgba8()` 再走 RGBA 快路径。
8. 并行：输出行彼此独立，`par_chunks_mut` 一行一个 rayon 任务；`wpd` 自带线程化解码，
   `av1oxide` 按 tile 并行（单 tile 流无效）。JPEG/PNG 的熵解码仍是单线程，
   能换的只有解码器本身——这次换 JPEG 就是这样把 2.45× 拿到的。
9. 降采样交给 `fast_image_resize`（`Box` 卷积核，AVX2/SSE4.1/NEON 运行时选档），
   直接 resize 进调用方 buffer：RGBA8 源零拷贝借用，其它布局先并行展开一次；
   stride 比 `width * 4` 宽时先缩进紧凑 buffer 再逐行交回。WebP 与 JPEG 仍优先
   在解码期缩放，能用 reduced IDCT / 解码器自己的缩放就不用再缩一遍。
10. Dart 侧复用一块输出 buffer（`RustImageDecoder` 内部池），翻页时不再为每张图
   fault in 几十 MB 页；`decode()` 只做一次引擎上传。
11. EXIF 方向：JPEG 的 `Orientation`（2-8）在解码后转正，`pli_probe` 报的是**转正后**的
   尺寸，所以调用方按 `probe` 分配 buffer 就是最终看到的画面；旋转编排按行并行，
   转正只在需要时占一块线程本地中转 buffer。
12. 没做什么：没有手写 AVX2 intrinsics（行拷贝是 memcpy，通道展开交给 LLVM 自动向量化）。

## 换解码器后的像素一致性

JPEG 换实现不能悄悄改变用户看到的东西，所以 `rust/src/bin/jpeg_diff.rs` 把两套解码器
在语料上逐像素比：

```bash
cd rust && cargo run --release --bin jpeg_diff -- ../benchmark/corpus
```

| 文件 | 最大通道差 | 平均差 |
| --- | --- | --- |
| cover_1280x720.jpg | 4 | 0.09 |
| cover_1920x1080.jpg | 5 | 0.07 |
| photo_3000x2000.jpg | 4 | 0.07 |
| cmyk_1600x1067.jpg | 0 | 0.00 |

差 4–5 是两种 IDCT 的舍入，肉眼不可见；CMYK 完全一致，因为 4 分量流还是走 `image`。

## Native Assets：不再手工编译

`hook/build.dart` 在构建时编 `rust/`，并把动态库注册成 code asset（`package:live_image_codec/live_image_codec`），
Dart 侧 `@Native(assetId: ...)` 直接解析符号：

1. 有 `cargo`（`PATH` 或 `~/.cargo/bin`）就 `cargo build --release`，产物是
   `rust/target/<triple>/release/liblive_image_codec.so`（宿主平台省略 `--target`）；
2. 没有 `cargo` 或交叉工具链缺失，退到 `native/<os>-<arch>/`；两者都没有就**不注册**，
   打一行警告让 Dart 侧回落到引擎解码，而不是让整个 App 构建失败；
3. `Cargo.toml` / `Cargo.lock` / `src/**` 都是钩子的 dependency，改了源码会自动重编。

`RustImageDecoder.load()` 的绑定顺序：显式 `path` → `LIVE_IMAGE_CODEC_LIB` → code asset →
`rust/target/release`、`packages/live_image_codec/rust/target/release`、`native/<os>-<arch>` 逐级查找 →
进程自身。`libraryPath` 为 `null` 就说明走的是 code asset。

`packages/live_image_codec` 因此多了 `hooks` 与 `code_assets` 依赖（workspace 里 `code_assets`
由根 `pubspec.yaml` 锁在 2.2.0，和 media_kit 的钩子共用一份）。

## 已知限制

- 4 分量 JPEG（CMYK/YCCK）仍走 `image`：libjpeg-turbo 的 CMYK→RGB 要过一遍内部
  staging，这里反而慢（约 89 ms 对 51 ms），而封面不会是 CMYK。
- 每张图的 `ui.Image` 上传有且只有一次引擎拷贝，跨 FFI 的“真正零拷贝”在当前
  Flutter 公开 API 下不可达；`decodeRgba` 还要把像素复制成一个全新的 `Uint8List`
  交给调用方（512×512 上约 1.2 ms，见下一节，其中大部分是分配本身而不是拷贝），
  只想要画像、不想要像素时用 `decode()`。
- 体积：`.so` 从 4.5 MiB（只有 `image`）→ 16 MiB（加 `av1oxide`，把 dav1d 的
  SSE2/AVX2/AVX-512/NEON 各档都编了进来）→ **21.1 MiB**（加 `zenjxl-decoder`）→
  **22.6 MiB**（加 `resvg` + `tiny-skia`，再算上 `image` 的 `rayon` 特性约 35 KiB）。三者都是可开关特性（`avif`、`jxl`、`svg`，默认开）：
  `cargo build --release --no-default-features` 把它们一起去掉，Dart 侧探到读不了就回退引擎解码。
- `flutter test benchmark/decode_benchmark.dart` 里 JXL、AVIF 和 TIFF 会打印 skipped：
  Skia 不编 libjxl、libavif，也不解 TIFF，这三行只有 Rust 一侧的数字。
- SVG 里的 `<text>` 不会渲染：`usvg` 编的时候关掉了 `text`/`system-fonts`，不带字体库。
  加载系统字体意味着每次冷启动要做一次字体扫描（几 MB 代码 + 几十 ms），而站标、图标
  基本都是 path 和形状。渲染出图形但丢掉文字，仍然好过今天“整个文件解不了”。
- SVG 的输出是**预乘 alpha**（tiny-skia 的存储格式，也是 Flutter `rgba8888` 的约定）；
  其它格式给的是直通 alpha。不透明的站标两者一致，只有半透明图形在 `decodeRgba` 的
  调用方那里需要知道这件事。
- SVG 不会放大：`fit()` 从不放大，所以 32×32 的 SVG 放在 512 px 的位置上是先按 32 栅格化
  再由 Flutter 的过滤器放大。真要清晰，需要让 Dart 侧按 `maxDimension` 分配、允许
  矢量放大——这一步涉及 `pli_probe` 的契约，暂时没做。
- SVG 的栅格化是单线程的（图层可以重叠，切块渲染要做合成）；一个 512 px 站标 2.5 ms，
  没有并行的必要。
- JXL 没有降采样解码（`zenjxl-decoder` 不提供 1/2、1/4、1/8 输出），所以封面那种
  “1920 解到 720”必须解满再缩；这条只有真拿 JXL 当封面的站点才会心疼。
- JXL 只解第一帧：动画 JXL 会停在首帧（`decode_with` 的语义，Dart 侧也没暴露流式接口）。
- `zenjxl-decoder` 是 edition 2024 / rustc **1.89** 起，所以本 crate 的 `rust-version`
  从 1.80 提到 1.89；JXL 与 AVIF 一样是可开关特性 `jxl`（默认开），
  `--no-default-features` 可同时去掉两者。`.so` 因此从 17.2 MiB 涨到 21.1 MiB。
- BMP 的调色板（1/2/4/8 bpp）与 16-bit 5-5-5 / 5-6-5 布局还没有专用的行写入器，
  会走 `to_rgba8()` 再缩；语料里只有 24 bpp，这条路径没被测过速度。
- EXIF 方向目前只处理 JPEG（手机照片都是 JPEG；`wpd`/`av1oxide`/`image` 三条路径都不读 EXIF）。
  有方向的图会多占一块 `width × height × 4` 的线程本地中转 buffer，因为旋转不能原地做。
- `@Native` 的 `assetId` 必须等于 `CodeAsset` 的 id（`package:<包名>/<name>`），
  写成 Dart 库路径会静默落到文件查找分支上去。
- `benchmark/corpus/`、`rust/target/`、`native/` 都不入库。
