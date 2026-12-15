# live_image_codec — 基准对比

解码库 `rust/`（Rust，只解码）对比 Flutter 自带解码器（Skia / `ui.instantiateImageCodec`）。
机器：Linux 云主机，2 核，3 GiB；rustc 1.100.1，Flutter 3.50.1；`--release`（`lto=fat`、`codegen-units=1`）。

## 怎么复现

```bash
cd packages/live_image_codec
python3 benchmark/make_corpus.py       # 生成确定性的合成素材（不入库）
bash tools/build_native.sh             # cargo build --release + 复制到 native/<os>-<arch>
(cd rust && ./target/release/pli_bench ../benchmark/corpus --iters 11)   # Rust 侧
flutter test benchmark/decode_benchmark.dart                            # 同进程对比 Skia
```

素材由 `benchmark/make_corpus.py` 合成（渐变 + 色块 + 噪点），不是任何平台的真实图片：
封面 1280×720 / 1920×1080、手机截图 1080×2400、带 alpha 的头像 256×256、24 帧 GIF、
无损与有损 WebP、BMP、LZW TIFF、CMYK JPEG。

## Rust 单次解码（`pli_bench`，热循环，buffer 复用）

| 文件 | 体积 | 尺寸 | 中位 | 最好 | MPix/s |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 1.5 MiB | 480×270 | 1.21 ms | 1.13 ms | 106.8 |
| avatar_256x256.png | 138 KiB | 256×256 | 0.63 ms | 0.58 ms | 104.6 |
| cmyk_1600x1067.jpg | 2.9 MiB | 3000×2000 | 68.83 ms | 67.58 ms | 87.2 |
| cover_1280x720.jpg | 141 KiB | 1280×720 | 4.57 ms | 4.32 ms | 201.6 |
| cover_1920x1080.jpg | 365 KiB | 1920×1080 | 11.43 ms | 10.44 ms | 181.5 |
| photo_1600x900.webp | 108 KiB | 1600×900 | 7.41 ms | 7.28 ms | 194.3 |
| photo_1600x900_lossless.webp | 2.0 MiB | 1600×900 | 21.92 ms | 21.75 ms | 65.7 |
| photo_3000x2000.jpg | 1.1 MiB | 3000×2000 | 32.29 ms | 31.71 ms | 185.8 |
| photo_800x600.bmp | 1.4 MiB | 800×600 | 1.47 ms | 1.29 ms | 326.0 |
| photo_800x600.tif | 1.5 MiB | 800×600 | 12.32 ms | 11.96 ms | 39.0 |
| screenshot_1080x2400.png | 4.6 MiB | 1080×2400 | 15.52 ms | 15.18 ms | 167.1 |
| **合计** | **15.8 MiB** | **21.6 MPix** | **177.6 ms** | | **121.8** |

## 同进程对比 Skia（`flutter test benchmark/decode_benchmark.dart`）

`rust decode` = 直接调 `pli_decode_into`（无 Dart 侧拷贝）；`rust image` = 解码 + `ui.ImageDescriptor.raw` 上传；
`flutter` = `ui.instantiateImageCodec`。`decode x` / `image x` 为 Skia 相对 Rust 的倍数（>1 表示 Rust 更快）。

| 文件 | rust decode | rust image | flutter | decode x | image x |
| --- | --- | --- | --- | --- | --- |
| anim_480x270.gif | 1.20 ms | 2.94 ms | 4.39 ms | 3.66 | 1.49 |
| avatar_256x256.png | 0.59 ms | 1.63 ms | 2.27 ms | 3.82 | 1.40 |
| cmyk_1600x1067.jpg | 69.66 ms | 113.82 ms | 96.66 ms | 1.39 | 0.85 |
| cover_1280x720.jpg | 4.82 ms | 12.09 ms | 7.20 ms | 1.49 | 0.60 |
| cover_1920x1080.jpg | 10.99 ms | 27.70 ms | 16.75 ms | 1.52 | 0.60 |
| photo_1600x900.webp | 8.27 ms | 9.84 ms | 13.14 ms | 1.59 | 1.34 |
| photo_1600x900_lossless.webp | 22.96 ms | 25.54 ms | 26.04 ms | 1.13 | 1.02 |
| photo_3000x2000.jpg | 32.17 ms | 76.20 ms | 49.93 ms | 1.55 | 0.66 |
| photo_800x600.bmp | 1.59 ms | 2.61 ms | 1.25 ms | 0.78 | 0.48 |
| screenshot_1080x2400.png | 15.87 ms | 38.76 ms | 46.22 ms | 2.91 | 1.19 |
| **合计** | **168.13 ms** | **311.13 ms** | **263.85 ms** | **1.57** | **0.85** |

封面路径（1920×1080 → 720 px）：Rust 21.25 ms，Skia 7.15 ms（0.34×）。

## 结论，以及为什么

**Rust 更快的地方**

- 纯解码合计 **1.57×**（168 ms vs 264 ms）：PNG 截图 2.9×、头像 3.8×、GIF 3.7×、
  有损 WebP 1.6×、无损 WebP 1.1×、大 JPEG 全尺寸 1.55×（32 ms vs 50 ms）。
- 有损 WebP 换成了 [`wpd`](https://github.com/halidecx/wpd)（纯 Rust + 可移植 SIMD）：
  36 ms → 7.4 ms，是这次对比里最大的一笔，也是 `image-webp` 与 libwebp 的真实差距。
- TIFF / EXR / HDR / DDS / TGA / PNM / QOI：**Skia 根本不解**，Rust 解，
  这些格式是净增能力，不是速度问题。

**Rust 更慢的地方（可解释、已知）**

- 缩到 720 px 的 JPEG 封面 0.34×：Skia（libjpeg-turbo）在 IDCT 阶段就按
  1/2、1/4、1/8 出小图（reduced IDCT），我们解满尺寸再 box 降采样。纯 Rust 这边
  没有等价能力：`zune-jpeg` 的 `DecoderOptions::set_max_width/height` 只是尺寸上限
  （超了报错），不缩放；`jpeg-decoder` 也没有。要单次解码追平只能接 libjpeg-turbo
  （C，`mozjpeg` crate）或自己 fork zune-jpeg 改 IDCT。工程上更划算的是缓存缩略图。
  WebP 没有这个问题：`wpd` 的 `Options::scale` 在解码时缩放，不额外解一次。
- BMP 0.78×：`image` 的 BMP 走通用像素管线，Skia 有专门的快路径；BMP 只在本地文件出现，优先级低。
- `rust image` 列普遍比 `rust decode` 多 2–45 ms：`ui.ImmutableBuffer.fromUint8List`
  必须把像素拷进引擎（Flutter 未公开“从 native 指针建 ImmutableBuffer”的接口），
  这份拷贝躲不掉。这里测到的 45 ms 是 `flutter test` 的 JIT 下 typed-data 拷贝
  （约 0.5 GB/s）；release AOT 下的 memcpy 是几毫秒量级，**真机上 `image x` 一列会明显好于此处**，
  `decode x` 一列不受影响。

**优化都做了什么**（`rust/src/lib.rs`、`rust/src/sample.rs`、`rust/src/webp.rs`）

1. 只解码：`image` 关闭所有编码器特性，只开解码格式（JPEG、PNG、GIF、BMP、ICO、TIFF、TGA、DDS、HDR、EXR、PNM、QOI、farbfeld）；WebP 交给 `wpd`。
2. 一次成型：解码结果**直接采样进调用方的 RGBA8 buffer**，不再先 `to_rgba8()` 再拷贝；
   4000×3000 的图在 720 px 目标下不会先占 48 MB。WebP 更是由 `wpd::next_frame_into`
   直接写进同一块 buffer（无损静图还能把它当作解码画布）。
3. 零中间态：RGBA8 源按行 `memcpy`（SSE2/AVX2）；RGB→RGBA 四像素一组写 `u32`；
   灰度/灰度+alpha 各有专用行循环；16-bit 取高字节后走同一条快路径。
4. 并行：输出行彼此独立，`par_chunks_mut` 一行一个 rayon 任务；`wpd` 自带线程化解码；
   JPEG/PNG 的熵解码仍是单线程，这也是总加速只有 1.5× 左右的原因——瓶颈在熵解码。
5. 降采样用整数 box filter 直接算进目标 buffer；WebP 走解码期缩放。
6. Dart 侧复用一块输出 buffer（`RustImageDecoder` 内部池），翻页时不再为每张图
   fault in 几十 MB 页；`decode()` 只做一次引擎上传。
7. 没做什么：没有手写 AVX2 intrinsics（行拷贝是 memcpy，通道展开交给 LLVM 自动向量化），
   继续压榨熵解码要换解码器，而不是换 SIMD。

## 已知限制

- 不支持 AVIF（需要 C 的 dav1d/rav1e；`image` 的 `avif` 特性未开）。
- JPEG 没有 reduced IDCT，大图缩略解码慢于 Skia（纯 Rust 无此能力，见上）。
- 每张图的 `ui.Image` 上传有且只有一次引擎拷贝，跨 FFI 的“真正零拷贝”在当前
  Flutter 公开 API 下不可达；`decodeRgba` 会额外复制一份像素给调用方，需要零拷贝时用 `decode()`。
- `benchmark/corpus/`、`rust/target/`、`native/` 都不入库。
