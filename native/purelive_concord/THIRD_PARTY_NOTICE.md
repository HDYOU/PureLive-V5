# 第三方声明

`libpurelive_concord.so` 把 [Concord](https://github.com/concord-net/concord) 原样编进来，
只做了一层 `pl_concord_*` 前缀的 C 入口，没有修改 Concord 的源码。

- Concord：Copyright (C) Concord 贡献者，GNU General Public License v3.0（见 `../concord-src/LICENSE`，
  随库一同以 GPL-3.0 文本分发，商业再分发前请自行核对）。
- 本项目整体以 AGPL-3.0 发布。AGPL-3.0 允许与 GPL-3.0 的代码合成为一个作品，合成后的作品按
  AGPL-3.0 分发，因此这里把 `libpurelive_concord.so` 一并置于 AGPL-3.0 之下。
- 与已有的 sing-box（同为 GPL-3.0）一致：`libpurelive_singbox.so` 的许可处理方式就是先例。

锁定的 Concord 版本写在 `Cargo.toml`（tag `v0.1.1+3`）与 `Cargo.lock`（精确 commit）里。
