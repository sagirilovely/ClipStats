# v3.2 解压功能 · 技术方案

> 状态：**已实现**（v3.2.0）
> 上游调研：[RESEARCH.md](./RESEARCH.md)
> 范围：只做解压；不做压缩、不做菜单栏入口、不做剪贴板/拖拽入口。

---

## 1. 范围与交互

| 决策 | 结论 |
| --- | --- |
| 入口 | 仅访达右键：`浏览并解压…` / `解压到…` |
| 目标目录 | **每次**弹出文件夹选择器 |
| 同名冲突 | **每次**询问：覆盖 / 自动重命名 / 跳过 / 取消 |
| 浏览 | 压缩包内容窗口，支持搜索、多选、选择性解压 |
| 编码 | 非 UTF-8 文件名用系统 `bsdtar --options hdrcharset=GB18030` 兜底 |
| 版本 | 3.2.0（build 17） |
| 引擎 | 官方 7-Zip 26.06 `7zz`，universal（arm64 + x86_64） |

不做：压缩、RAR 创建、SFX、向已有归档追加/删除、菜单栏入口、剪贴板文件入口、拖拽。

---

## 2. 文件结构

| 文件 | 职责 |
| --- | --- |
| `Sources/Archive/ArchiveFormats.swift` | 扩展名识别、分卷识别、首卷归一化、归档名推导（主 App 与 appex 共用） |
| `Sources/Archive/ArchiveModels.swift` | `ArchiveEntry` / `ArchiveInfo` / 路径与乱码判断 |
| `Sources/Archive/ArchiveRunner.swift` | 定位 7zz、同步执行、错误文案 |
| `Sources/Archive/ArchiveJob.swift` | 流式执行、百分比/当前文件解析、取消 |
| `Sources/Archive/ArchiveProbe.swift` | `7zz l -slt` 解析、加密探测、GBK 兜底列表 |
| `Sources/Archive/ZipInspector.swift` | 直接读 ZIP 中央目录判断非 UTF-8 文件名 |
| `Sources/Archive/ArchiveQuarantine.swift` | 传播 `com.apple.quarantine` |
| `Sources/Archive/ArchiveExtractor.swift` | 临时目录、解压、移动、冲突策略、quarantine |
| `Sources/Archive/ArchiveCoordinator.swift` | 访达 URL、密码循环、目标选择、冲突询问、进度/HUD 编排 |
| `Sources/UI/ArchiveProgressPanel.swift` | 液态玻璃进度窗（可取消） |
| `Sources/UI/ArchiveBrowserWindow.swift` | 压缩包内容窗口（搜索/多选/选择性解压） |
| `scripts/fetch-7zip.sh` | 下载 arm64 + x64、SHA256 校验、`lipo` 合成 universal |

修改：

- `Sources/FinderExt/FinderExt.swift`：菜单项 + `clipstats://archivebrowse|archiveextract`。
- `Sources/App/FinderBridge.swift`：URL host 分发。
- `Sources/App/AppDelegate.swift`：`markReady()`、退出清理、外观同步、诊断。
- `Makefile` / `scripts/package.sh` / `scripts/build-appex.sh` / CI：打包、签名、校验 7zz。
- `Resources/Info.plist`、`FinderExt-Info.plist`：3.2.0 / 17。
- `THIRD_PARTY_NOTICES.md`：7-Zip 许可与校验和。
- README / README_EN：功能说明。

---

## 3. 数据流

```text
Finder 右键（Sandbox appex）
   └─ clipstats://archivebrowse|archiveextract?path=…
         │
FinderBridge → ArchiveCoordinator
   ├─ ArchiveFormats.firstVolume   （.partNN / .rNN / .001 / .z01）
   ├─ ArchiveProbe.probe           （7zz l -slt -p；加密探测）
   │     └─ 头加密 → 密码对话框 → 重新 probe
   ├─ ArchiveBrowserWindow         （浏览 + 多选）
   ├─ NSOpenPanel                  （每次选目标目录）
   ├─ 冲突检查 → NSAlert           （覆盖/重命名/跳过/取消）
   ├─ ArchiveExtractionTask
   │     ├─ 临时目录 .clipstats-extract-<UUID>
   │     ├─ 7zz x（密码走 stdin；-bsp1 -bb1）
   │     ├─ 失败/取消/密码错误 → 删除临时目录
   │     └─ 成功 → 移动到目标（冲突策略）→ quarantine
   └─ FinderHUD + 可选 Finder reveal
```

---

## 4. 关键实现约定

### 4.1 密码

- 头加密：`7zz l -slt -p` 用空密码探测；失败 → 弹密码框。
- 列表成功后若条目 `Encrypted = +`，解压前再弹一次密码。
- 密码通过 **stdin** 传给 7zz（不传 `-p`），不出现在 `ps` 参数里；不写日志、不落盘；只在内存里按归档路径缓存到 App 退出。
- 密码错误：删除临时目录，弹「密码错误，请重试」，重新执行。

### 4.2 分卷

- `.part01.rar` / `.part1.rar`、`.r00`、`.7z.001`、`.zip.001`、`.z01`。
- 用户选中任意一卷都归一化到第一卷；找不到第一卷给明确提示。
- 支持在访达里同时选中同一组的所有分卷；主 App 会归一到第一卷。

### 4.3 临时目录

- 位于目标目录**内部**（`.clipstats-extract-<UUID>`，`0700`），目标可写就一定能建，且与最终落位同卷；成功后按冲突策略上移。
- 失败 / 取消 / 密码错误立即删除，避免 ZIP/RAR 错误密码留下的 0 字节文件。
- 启动解压时清理目标目录下超过 24 小时的 `.clipstats-extract-*` 残留。

### 4.4 冲突

- 解压前按 top-level 名称检查目标目录；冲突才弹窗。
- 覆盖：目录合并、文件替换。
- 自动重命名：顶层整体改名（`src 2`）；目录合并时嵌套文件单独改名。
- 跳过：跳过冲突的顶层项。
- 取消：不执行。

### 4.5 安全

- 拒绝 `../`、绝对路径、7zz 标记为不安全的归档。
- 7zz 用 `-spod` 关闭 `-o` 里的 `*` 替换；两段管道会检查**所有** stage 的退出码，避免截断的 `.tar.gz` 假成功。
- 解压后、落位前再校验一次符号链接：绝对/相对逃逸链接会被拒绝或改写为相对路径。
- 默认 `-xr!__MACOSX -xr!._*`。
- 传播归档的 `com.apple.quarantine` 到解出的顶层项及子树；不自动打开任何解出的文件。
- 不打包 RARLAB `rar`/`unrar`；RAR 由 7-Zip 解码。

### 4.6 GBK

- ZIP：`ZipInspector` 读中央目录，检查 UTF-8 flag 与原始字节；非 UTF-8 → `bsdtar -tvf --options hdrcharset=GB18030` 列目录，解压也走 bsdtar。
- RAR：7zz 输出出现 U+FFFE/U+FFF0 等替换字符时尝试 bsdtar；失败则取消并提示，避免解出乱码。
- 加密 / 分卷 + 非 UTF-8：当前版本明确提示不支持（bsdtar 无法处理加密/分卷）。

---

## 5. 构建与发布

```bash
./scripts/fetch-7zip.sh    # 下载 + SHA256 + lipo → build/tools/7zz
make bundle                # 编译 + 装配 + 签 7zz/appex/app
ARCH=universal ./scripts/package.sh
```

- 7zz 在 `Contents/Resources/7zz`，先于 appex/app 签名。
- CI 构建前跑 `fetch-7zip.sh`，并校验 `lipo -archs` 为 `x86_64 arm64`。
- 版本 3.2.0 / build 17；发版仍由 `v*` tag 触发 `release.yml`。

---

## 6. 已知限制

- 不做压缩；RAR 创建不提供。
- 加密或分卷 + 老 GBK 文件名：提示不支持。
- 大归档（>数 GB）解压耗时长；进度按 7zz 的百分比显示。
- 解压到受 TCC 保护的目录（桌面/文稿/下载）首次会触发系统授权。
- 未公证（ad-hoc），首次打开仍需右键「打开」。

---

## 7. 测试矩阵

| 用例 | 预期 |
| --- | --- |
| zip / 7z / rar5 普通解压 | 文件数、内容、目录结构一致 |
| 7z AES / 头加密 | 无密码提示；错误密码可重试；错误密码不落盘 |
| ZIP AES / ZipCrypto | 同上 |
| RAR 数据加密 / 文件名加密 | 同上 |
| RAR part02 / 7z .002 / z01 | 自动定位第一卷并解压 |
| GBK ZIP | 列表与解压文件名正确 |
| 恶意 `../` | 拒绝解压 |
| 符号链接逃逸 | 不写出目标目录 |
| 同名冲突 | 覆盖/重命名/跳过/取消符合预期 |
| 取消 | 退出进程、清理临时目录 |
| 选择性解压 | 只解所选文件/目录 |
| 普通 tar.gz | 两段管道解出内层文件 |
