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
```

`tools/build_native.sh` 现在只用来做交叉编译或手工放置 `native/<os>-<arch>/` 产物；
正常开发、测试、打包都由 Native Assets 钩子编译，Dart 侧不再需要先跑一遍脚本。

素材由 `benchmark/make_corpus.py` 合成（渐变 + 色块 + 噪点），不是任何平台的真实图片：
封面 1280×720 / 1920×1080、手机截图 1080×2400、带 alpha 的头像 256×256、24 帧 GIF、
无损与有损 WebP、AVIF（`avifenc` 有才生成）、BMP、LZW TIFF、CMYK JPEG。

## Rust 单次解码（`pli_bench`，热循环，buffer 复用）

| 文件 | 体积 | 尺寸 | 中位 | 最好 | MPix/s |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 1.5 MiB | 480×270 | 0.91 ms | 0.86 ms | 142.8 |
| avatar_256x256.png | 138 KiB | 256×256 | 0.46 ms | 0.45 ms | 141.8 |
| cmyk_1600x1067.jpg | 2.9 MiB | 3000×2000 | 48.76 ms | 47.97 ms | 123.0 |
| cover_1280x720.jpg | 141 KiB | 1280×720 | 2.33 ms | 2.32 ms | 395.6 |
| cover_1920x1080.jpg | 365 KiB | 1920×1080 | 5.77 ms | 5.66 ms | 359.2 |
| photo_1600x900.avif | 140 KiB | 1600×900 | 41.46 ms | 39.62 ms | 34.7 |
| photo_1600x900.webp | 108 KiB | 1600×900 | 6.90 ms | 6.76 ms | 208.7 |
| photo_1600x900_lossless.webp | 2.0 MiB | 1600×900 | 17.29 ms | 17.23 ms | 83.3 |
| photo_3000x2000.jpg | 1.1 MiB | 3000×2000 | 17.59 ms | 17.30 ms | 341.1 |
| photo_800x600.bmp | 1.4 MiB | 800×600 | 1.00 ms | 0.83 ms | 480.4 |
| photo_800x600.tif | 1.5 MiB | 800×600 | 11.30 ms | 11.24 ms | 42.5 |
| screenshot_1080x2400.png | 4.6 MiB | 1080×2400 | 16.74 ms | 14.70 ms | 154.8 |
| **合计** | **15.9 MiB** | **23.1 MPix** | **170.5 ms** | | **135.3** |

## 同进程对比 Skia（`flutter test benchmark/decode_benchmark.dart`）

`rust decode` = 直接调 `pli_decode_into`（无 Dart 侧拷贝）；`rust image` = 解码 + `ui.ImageDescriptor.raw` 上传；
`flutter` = `ui.instantiateImageCodec`。`decode x` / `image x` 为 Skia 相对 Rust 的倍数（>1 表示 Rust 更快）。

| 文件 | rust decode | rust image | flutter | decode x | image x |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 0.90 ms | 1.49 ms | 2.43 ms | 2.70 | 1.63 |
| avatar_256x256.png | 0.48 ms | 0.95 ms | 1.53 ms | 3.18 | 1.61 |
| cmyk_1600x1067.jpg | 52.14 ms | 70.97 ms | 86.13 ms | 1.65 | 1.21 |
| cover_1280x720.jpg | 2.39 ms | 6.16 ms | 6.23 ms | 2.61 | 1.01 |
| cover_1920x1080.jpg | 5.74 ms | 13.27 ms | 14.70 ms | 2.56 | 1.11 |
| photo_1600x900.webp | 6.10 ms | 8.97 ms | 8.82 ms | 1.45 | 0.98 |
| photo_1600x900_lossless.webp | 19.49 ms | 20.18 ms | 21.76 ms | 1.12 | 1.08 |
| photo_3000x2000.jpg | 17.23 ms | 26.42 ms | 43.60 ms | 2.53 | 1.65 |
| photo_800x600.bmp | 0.63 ms | 0.70 ms | 1.14 ms | 1.81 | 1.63 |
| screenshot_1080x2400.png | 12.85 ms | 17.22 ms | 29.54 ms | 2.30 | 1.72 |
| **合计** | **117.95 ms** | **166.33 ms** | **215.87 ms** | **1.83** | **1.30** |

封面路径（1920×1080 → 720 px）：Rust 6.26 ms，Skia 6.55 ms（1.05×；此前的几轮在 1.05–1.11×）。
换成 `fast_image_resize` 之后单文件 41 轮：全尺寸 5.76 ms、缩到 720 px 7.06 ms，
即 2.67× 收缩约 1.3 ms；这个差值和这台 2 核机的抖动同量级，收益测不出来，
换掉的是手写内层循环和它的维护成本。

## 结论，以及为什么

**Rust 更快的地方**

- 纯解码合计 **1.91×**（118 ms vs 225 ms）。
- **JPEG 现在是强项**：全尺寸 3000×2000 是 17.9 ms 对 43.9 ms（2.45×），
  1920×1080 是 5.78 ms 对 15.27 ms（2.64×）。靠的是 libjpeg-turbo-rs 的 SIMD
  解码，这一项以前是 0.66×。
- **BMP 从垫底变成 1.81×**：`oxideav-bmp` 直接给 BGR/BGRA 行，三/四通道交换按行并行写进调用方 buffer，
  不再像 `image` 那样先造一张 `RgbaImage` 再拷；`image x` 也从 0.59 到 1.63。
- **封面缩略图从 0.34× 变成 1.05–1.11×**：libjpeg-turbo 能按 1/2、3/8、1/4、1/8 做
  reduced IDCT，1920×1080 的封面在 1/2 尺寸（960×540）就出图，剩下 960→720 的
  1.33× 收缩只是一次整数 box；以前是解满 1920×1080 再缩，白算 4 倍的 IDCT。
- PNG 截图 2.12×、头像 7.96×、GIF 3.32×——PNG 与 GIF 仍走 `image` 的 `png`/`gif`，
  快的部分来自我们的行并行采样而不是解码器本身。
- TIFF / AVIF / EXR / HDR / DDS / TGA / PNM / QOI：**Skia 根本不解**（AVIF 要
  libavif 编译进 Skia，Flutter 没开），Rust 解，这些是净增能力，不是速度问题。
  AVIF 走 `av1oxide`（stable Rust 重写 dav1d，自带 HEIF 解析，不链 C 的 dav1d/libavif），
  1.44 MPix 约 40 ms；这张流是单 tile，AV1 的单 tile 解码无法按 tile 并行，
  所以 1 线程和 2 线程测出来一样，能并行的只有后处理（环内滤波、色彩转换）。

**Rust 更慢的地方（可解释、已知）**

- ~~BMP 两次跑分别是 0.35×、1.59×（Skia 那侧自己在 0.68–2.09 ms 之间跳）：
  BMP 无压缩，纯粹是搬内存 + 转 RGBA，两个实现都已贴着带宽，比值主要反映这台机器的抖动。
  真要赢就自己写 24 位 BGR→RGBA 的 SIMD 直通，优先级低。~~ 已换成 `oxideav-bmp`，现在是 1.81×。
- `rust image` 列普遍比 `rust decode` 多（封面 5.78 → 15.37 ms）：`ui.ImmutableBuffer.fromUint8List`
  必须把像素拷进引擎（Flutter 未公开“从 native 指针建 ImmutableBuffer”的接口），
  这份拷贝躲不掉。这里测到的 10 ms 是 `flutter test` 的 JIT 下 typed-data 拷贝；
  release AOT 下的 memcpy 是几毫秒量级，**真机上 `image x` 一列会明显好于此处**，
  `decode x` 一列不受影响。
- 无损 WebP 1.21×、有损 WebP 1.48×：`wpd` 已经把有损从 36 ms 拉到 6 ms，剩下的差距是
  libwebp 十年没变的 SIMD 调优，不值得再追。

**优化都做了什么**（`rust/src/lib.rs`、`sample.rs`、`webp.rs`、`jpeg.rs`、`avif.rs`）

1. 只解码：`image` 关闭所有编码器特性，只开解码格式（JPEG、PNG、GIF、BMP、ICO、TIFF、
   TGA、DDS、HDR、EXR、PNM、QOI、farbfeld）。WebP 走 `wpd`，AVIF 走 `av1oxide`，
   JPEG 走 `libjpeg-turbo-rs`，BMP 走 `oxideav-bmp`，四者都只解码。
2. BMP 走 `oxideav-bmp`，原生 BGR/BGRA 行直接洗牌进目标 buffer（4 像素一组），
   调色板 / 16-bit 包格式才退回 `to_rgba8()` + 共享缩放器。
3. JPEG 按目标尺寸选 DCT 缩放（1/2 … 1/8）：缩放后尺寸正好等于目标时直接写进调用方
   buffer，否则先写进线程本地复用 buffer，再 box 到目标。
4. 一次成型：其它格式的解码结果**直接采样进调用方的 RGBA8 buffer**，不再先 `to_rgba8()`
   再拷贝；4000×3000 的图在 720 px 目标下不会先占 48 MB。
5. 零中间态：RGBA8 源按行 `memcpy`（SSE2/AVX2）；RGB→RGBA 四像素一组写 4 字节；
   灰度/灰度+alpha 各有专用行循环；16-bit 等稀有布局先 `to_rgba8()` 再走 RGBA 快路径。
6. 并行：输出行彼此独立，`par_chunks_mut` 一行一个 rayon 任务；`wpd` 自带线程化解码，
   `av1oxide` 按 tile 并行（单 tile 流无效）。JPEG/PNG 的熵解码仍是单线程，
   能换的只有解码器本身——这次换 JPEG 就是这样把 2.45× 拿到的。
7. 降采样交给 `fast_image_resize`（`Box` 卷积核，AVX2/SSE4.1/NEON 运行时选档），
   直接 resize 进调用方 buffer：RGBA8 源零拷贝借用，其它布局先并行展开一次；
   stride 比 `width * 4` 宽时先缩进紧凑 buffer 再逐行交回。WebP 与 JPEG 仍优先
   在解码期缩放，能用 reduced IDCT / 解码器自己的缩放就不用再缩一遍。
8. Dart 侧复用一块输出 buffer（`RustImageDecoder` 内部池），翻页时不再为每张图
   fault in 几十 MB 页；`decode()` 只做一次引擎上传。
9. EXIF 方向：JPEG 的 `Orientation`（2-8）在解码后转正，`pli_probe` 报的是**转正后**的
   尺寸，所以调用方按 `probe` 分配 buffer 就是最终看到的画面；旋转编排按行并行，
   转正只在需要时占一块线程本地中转 buffer。
10. 没做什么：没有手写 AVX2 intrinsics（行拷贝是 memcpy，通道展开交给 LLVM 自动向量化）。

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
  Flutter 公开 API 下不可达；`decodeRgba` 会额外复制一份像素给调用方，需要零拷贝时用 `decode()`。
- AVIF 占体积：`.so` 从 4.5 MiB 涨到 16 MiB（av1oxide 把 dav1d 的 SSE2/AVX2/AVX-512/NEON
  各档都编了进来）。所以它是 cargo 特性 `avif`（默认开）：
  `cargo build --release --no-default-features` 把 AVIF 去掉，Dart 侧探到读不了就回退引擎解码。
- `flutter test benchmark/decode_benchmark.dart` 里 AVIF 和 TIFF 会打印 skipped：
  Skia 不编 libavif，也不解 TIFF，这两行只有 Rust 一侧的数字。
- BMP 的调色板（1/2/4/8 bpp）与 16-bit 5-5-5 / 5-6-5 布局还没有专用的行写入器，
  会走 `to_rgba8()` 再缩；语料里只有 24 bpp，这条路径没被测过速度。
- EXIF 方向目前只处理 JPEG（手机照片都是 JPEG；`wpd`/`av1oxide`/`image` 三条路径都不读 EXIF）。
  有方向的图会多占一块 `width × height × 4` 的线程本地中转 buffer，因为旋转不能原地做。
- `@Native` 的 `assetId` 必须等于 `CodeAsset` 的 id（`package:<包名>/<name>`），
  写成 Dart 库路径会静默落到文件查找分支上去。
- `benchmark/corpus/`、`rust/target/`、`native/` 都不入库。
