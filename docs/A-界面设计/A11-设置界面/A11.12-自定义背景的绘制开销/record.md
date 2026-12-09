# A11.12 记录

## 分析

1. 背景在根层：`apps/pure_live/lib/app/app.dart:454` 把整个导航器包进 `CustomBackgroundFrame`，手机和桌面每一页的每一帧都在它上面合成。
2. 旧实现按帧付费的两笔：`Image.file(..., fit: cover)` 把最长 2560 px 的 PNG 每帧按屏幕重新缩放（`Image` 默认中等滤波），`ColoredBox(surface × mask)` 再盖一层全屏半透明。飞行弹幕（`DanmakuOverlay`，60/120 fps）每次重绘都要连带这两笔。
3. 同一帧里还有：`Theme.scaffoldBackgroundColor` 被改成透明，页面层不再不透明，背景不会被不透明页面剔掉，直播间这种几乎全遮住的页面也在付背景的钱。
4. 只有持续动画的页面会暴露：聊天列表滚动停下就不掉帧，飞行弹幕一直在动，所以先表现为“飞行弹幕卡顿”。

## 改动

- `apps/pure_live/lib/shared/background/custom_background.dart`
  - 新增 `bakeCustomBackground(file, pixels, fit, scrim)`：按屏幕需要解码（cover 时按屏取够、其余最多 1:1、从不放大源图），把图片按 `BoxFit` 画进 `pixels` 大小画布并在上面画遮罩，`toImage` 得到一张位图；临时 `ui.Image`、`Codec`、`Descriptor`、`ImmutableBuffer`、`Picture` 全部释放。
  - 新增 `_BakedBackground`：文件/适配/遮罩/屏幕像素变化时重做；首张立即做（不留空窗），之后等 120 ms 让窗口拖动停下来再重做；新位图就绪后替换并释放旧的；失败保留上一张。
  - 图片分支改为 `RepaintBoundary(RawImage(fit: 1:1, FilterQuality.none))`；纯色分支保持原来的 `ColoredBox` 两层（全屏纯色填充本来就便宜），主题底色为全透明时不再画那层 `ColoredBox`。
- `apps/pure_live/test/shared/background/custom_background_test.dart`
  - 新增“图片被压成恰好屏幕大小的位图，遮罩已经烘进去”（检查尺寸和像素 RGBA）。
  - 新增“配置图片后页面下画的是压好的 `RawImage`，没有 `Image`，且不拦截点击”。

## 验证

- `dart analyze lib test`（apps/pure_live）：无问题。
- 本机 `flutter test`（apps/pure_live）仍受 native assets 缺 GTK/xi 限制起不来，app 层两条新用例未能在此环境执行；`bakeCustomBackground` 的实现在隔离的临时 Flutter 包里跑通（400×800 屏幕、3000×100 源图、50% 黑遮罩 → 输出 400×800，角落像素 RGBA `0,127,0,255`，与预期一致）。
- 帧率需真机确认：同一房间、开启背景图片、飞行弹幕满屏时的掉帧比例。
