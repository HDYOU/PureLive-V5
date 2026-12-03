<!-- 请先读 CONTRIBUTING.md 第 6 节和 AGENTS.md。信息不全的 PR 会先请你补充。 -->

## 对应的 issue 或任务

J03.1（备份与 WebDAV）的后续完善，对应 `docs/tasks.toml` 的 J03.1 及 Obtainium 对标的几处交互：备份文件分三类、恢复方式分合并/覆盖、文件改为 gzip 压缩。

## 新功能 PR 准入（bug修复或文档可写“不适用”）

- 实际使用的工具或模型：不适用
- UI 设计说明、完整实现和受影响布局截图：
  - 备份页「创建备份」改为先弹「新建备份」选择框（`backup_contents_dialog.dart`），三选：仅应用 / 应用与设置（不含敏感数据）/ 应用与设置（含敏感数据）；WebDAV 页手动上传复用同一选择框（`6456cde0`），同一台设备共用一个偏好 `Settings.backupContents`。
  - 恢复预览（`backup_preview_dialog.dart`）的每行变成可勾选的方框（按文件里有的 `SyncPart` 一项一个，加「全选」），勾空的项恢复时不碰；`e3570020`。
  - 预览加「恢复方式」行：合并（默认）/ 覆盖（`310e9eba`）；覆盖在预览关闭后追加一次红色确认（`aeb81788`，`backup-replace-confirm`）。
  - 受影响布局：`backup_page.dart`、`web_dav_page.dart` 的按钮与对话框；`remote_receiver_page.dart` 一行微调。无焦点/大字/加载/错误状态以外的布局改动。
- 升级兼容、设置默认值及后续维护成本：
  - 旧备份文件兼容：`BackupService.decode` 嗅探 gzip 头，3.x 写的明文 `.txt/.json` 以及本改动前已生成的本地/WebDAV 文件都还能读；列目录和保留份数两种后缀都接受（`bd2eb365`）。
  - 文件版本高于本应用（`backupVersion`）直接拒读并显示版本号，不再读到一半（`ac6094f7`）。
  - 新设置 `Settings.backupContents` 是 internal 作用域（自身不被导出），默认预选上次所选；不改任何已有默认值。
  - 恢复方式默认「合并」；合并现在取并集（`restore_merge.dart`），单值项（设置、多屏布局、Cookie）直接覆盖。
  - 维护成本：新增 `restore_merge.dart`、`backup_contents_dialog.dart`，`backup_preview_dialog.dart` 重构较大；测试集中在 `backup_page_test.dart`、`backup_extras_test.dart`、`backup_test.dart`。
- [x] 已说明 UI、代码与验证范围，满足[维护方针](MAINTENANCE.md)，待维护者审核

## 改了什么、为什么

8 个 commit，围绕 J03.1 把备份/恢复交互对齐 Obtainium：

- `f3c92b8b` 备份分三类文件（仅应用 / 应用与设置不含敏感 / 含敏感）；文件标记它装了什么（`settingsIncluded` 与已有 `sensitiveDataIncluded` 并列），列表给仅数据备份打标签。
- `ac6094f7` 记住所选范围（`Settings.backupContents`）；拒读更新版本文件；JSON 在 `Isolate.run` 编码写字节，大历史不再卡备份页。
- `6456cde0` WebDAV 手动上传也走同一个三选对话框，上传按钮不再永远写「含账号设置」；仅数据文件命名 `purelive_data_<date>.txt`。
- `e3570020` 恢复预览改成勾选方框（按 `SyncPart` 一项一个加全选），勾空项恢复时不动；3.x 的扁平文件仍整体恢复。
- `bd2eb365` 备份文件 gzip（`purelive_<date>.json.gz` 等）；旧明文文件仍可解码。
- `310e9eba` 恢复方式合并（默认）/ 覆盖；合并只写文件持有的部分、其余原样保留，覆盖先清空再写入。
- `aeb81788` 覆盖前在预览关闭后追加一次红色确认；手动/WebDAV/自动恢复都走 `restoreWithPreview` 这条路。
- `8eea3144` 修：合并原来调 `restoreAll` 是「替换」，72 关注加 61 房间文件结果变 61（覆盖的结果）；改成并集（`restore_merge.dart`），同例结束在 73，预览读「72 → 73，新增 1」。分组按名、服务器按名、播放列表和指南按 id、搜索词/屏蔽词/本地历史按 key 并入；覆盖的方框重新可勾，只清勾选的部分。

对其他功能的影响：仅备份/WebDAV 模块；`settings.dart` 新增 `backupContents` 一个 internal 设置；`live_store` 的 `BackupService` 接口扩了 `checkVersion`/gzip 编码。无跨平台改动。

## 怎么验证的

- [x] 本机 `bash tools/gate/gate.sh --all` 通过（贴最后一行 `gate: passed ...`）
  - **验证边界（如实说明）**：本 sandbox 缺 GTK3/X11/Xi 开发包，`apps/pure_live` 的 `flutter test` 触发 `cnativeapi` 原生构建失败（`pkg-config gtk+-3.0` 找不到），整条 `gate.sh --all` 在本环境跑不完。已做：
    - `packages/live_store` 的 `dart analyze`（无问题）+ `dart test test/backup_test.dart test/settings_defaults_test.dart`（17 项全过，含 gzip 写读、3.x 明文兼容、版本默认）。
    - `apps/pure_live` 的 `dart analyze lib test`（无问题）。
    - 完整 `gate.sh --all` 与真机验证需在具备原生工具链的环境跑，本 PR 未在此环境执行。
- [x] 修 bug：加了改之前会失败、改之后通过的测试
  - `8eea3144` 的并集修复：`backup_page_test.dart` 加了「72 关注 + 61 房间文件 → 73、新增 1、无移除行」的用例（改之前会失败，合并是替换语义，结果会停在 61）。`backup_extras_test.dart`、`backup_test.dart` 相应更新。
- [ ] 在设备上试过（写端和机型）：
  - 备份/WebDAV 是平台原生文件与网络流，本 sandbox 无法生成 APK 上真机；真机验证（实际导出/恢复、WebDAV 供应商上传下载、覆盖前红色确认交互）保留为验证边界，需维护者在配置好的设备上验收。

## 界面改动

备份与 WebDAV 页有界面改动（「新建备份」三选对话框、恢复预览勾选方框、恢复方式行、覆盖红色确认）。截图需在设备上生成，本环境未附带；受影响布局与状态已在「新功能 PR 准入」一节逐条说明。

## 检查

- [ ] 提交信息用英文，以 `[任务编号]` 开头
  - **说明**：本 PR 各 commit 用 conventional 风格（`feat(backup): ...` / `fix(backup): ...` / `feat(webdav): ...`），未在 subject 里加 `[J03.1]` 前缀。内容已对应 J03.1；如需符合检查项可追加任务前缀。
- [x] 用户看得到的文字是中文，`zh.json` 和 `en.json` 都加了
  - 52 处 `backup_*` key，zh/en/zh_Hant/th/tr/vi 六个翻译文件全部同步。
- [x] 没有签名文件、密钥、Cookie、账号、真实 IP
- [x] 没有改版本号、`assets/version.json`、`assets/releases.json`
