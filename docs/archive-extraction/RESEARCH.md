# ClipStats 解压缩功能 · 技术调研

> 状态：**调研完成，未写实现代码**
> 日期：2026-12-13
> 目标：为 ClipStats 增加「解压 zip / rar / 7z 等压缩包」能力，要求高性能、支持分卷、支持用户输入密码解密，不破解密码。
> 结论：**内置官方 7-Zip 26.06 的 `7zz` 命令行引擎**，由主 App 以子进程方式调用；不引入 libarchive 作为主引擎，不打包 unrar/rar。

---

## 0. 一页结论

| 问题 | 结论 |
| --- | --- |
| 用什么引擎 | 官方 7-Zip `7zz` 26.06（arm64 + x86_64 合成 universal，约 5.8 MB） |
| 能解哪些格式 | ZIP/ZIPX、7z、RAR/RAR5、TAR、GZ/BZ2/XZ/ZSTD、CAB、ISO、DMG、WIM、MSI 等 30+（7-Zip 能读的都能读） |
| 加密 | ZIP（ZipCrypto/AES-256）、7z（AES-256，含文件名加密 `-mhe`）、RAR4/5（数据与文件名加密）全部支持 |
| 分卷 | RAR `.part01.rar` / `.r00`、7z `.7z.001`、ZIP `.z01` 与 `.zip.001` 全部支持；**必须从第一卷开始** |
| 性能 | 同一 96 MB 数据集：7z 比系统 libarchive 快 **4.8×**；RAR 与 unrar 基本持平；ZIP 大文件略慢于 `ditto`，但多小文件场景更快 |
| 密码安全 | 密码通过 **stdin** 传给 `7zz`（不出现在 `ps` 命令行参数里），不写日志、不落盘 |
| 主要坑 | ① 密码错误会留下 0 字节文件 → 必须解压到临时目录再移动；② `tar.gz` 需要两段管道；③ 老 GBK 文件名会乱码（最大的中文场景风险） |
| 许可证 | 7-Zip：LGPL-2.1+ / BSD-3/2，RAR 解码部分带 **unRAR 限制**；允许随 App 分发，需附 License.txt 并提供源码；不得用于实现 RAR 压缩 |
| 体积代价 | App 从 6.4 MB → 约 12.2 MB（未压缩）；仍属轻量，但需要接受 |
| 建议版本 | **v3.2.0**（已确认：只做解压，不做压缩） |

**一句话：7-Zip 是唯一一个「一个引擎同时满足 ZIP/7Z/RAR + 加密 + 分卷 + 高性能 + macOS 原生 arm64」的现成方案，没有第二个同等省事的。**

---

## 1. 需求拆解与验收标准

| 能力 | 要求 | 验收方式 |
| --- | --- | --- |
| ZIP | 普通 / ZIPX / ZipCrypto / AES-256 | 真实样本 + 往返测试 |
| 7z | 普通 / AES-256 / 文件名加密 `-mhe` | 同上 |
| RAR | RAR4 / RAR5 / 加密数据 / 加密文件名 `-hp` | 同上 |
| 分卷 | RAR part/r00、7z .001、ZIP .z01/.zip.001；任选一卷都能定位到第一卷 | 选第 2 卷、选全部卷、缺卷三种用例 |
| 密码 | 用户输入，错误可重试；不破解、不字典 | 错误密码 / 空密码 / 中文密码 / 带空格密码 |
| 性能 | 大文件不卡 UI；7z 多线程解压；批量不串行卡死 | 1 GB 级归档 + 5000 小文件归档 |
| 安全 | 防 Zip-Slip、防符号链接逃逸、传播 quarantine、不自动打开 | 恶意样本 + 代码审查 |
| 兼容 | macOS 13+，arm64 + x86_64，无 Xcode（CLT-only） | `make bundle` / `package.sh` |
| 体积 | 不显著破坏「轻量」定位 | 记录 App 与发布包体积变化 |

---

## 2. 候选引擎对比

### 2.1 7-Zip `7zz`（推荐）

官方 macOS 包提供两个架构：`7z2606-mac.tar.xz`（arm64）与 `7z2606-mac-x64.tar.xz`（x86_64），各约 2.9 MB；`lipo` 合成 universal 后 **5.8 MB**，已实测可运行、可 ad-hoc 签名。

`7zz i` 的实测能力（节选）：

| 格式 | 读 | 写 | 加密 | 分卷 |
| --- | :---: | :---: | :---: | :---: |
| 7z | ✅ | ✅ | ✅ AES-256（含 `-mhe`） | ✅ `.001` |
| ZIP/ZIPX | ✅ | ✅ | ✅ ZipCrypto / AES-256 | ✅ `.z01` / `.zip.001` |
| RAR / RAR5 | ✅ | ❌ | ✅ 数据 + 文件名 | ✅ `.partN.rar` / `.r00` |
| TAR / GZ / BZ2 / XZ / ZSTD | ✅ | 多数 ✅ | — | — |
| CAB / ISO / DMG / WIM / MSI / CHM / XAR / VHD… | ✅ | ❌ | 视格式 | 视格式 |

关键事实（均在本机实测，见 §3）：

- **原生 arm64**，`LC_BUILD_VERSION minos 11.0`，只依赖 `libSystem` / `libc++`，macOS 13 无压力。
- **7z 解压是多线程的**：96 MB 数据解压 real 0.14 s，user 0.56 s（约 4 线程并行）。
- **RAR 解压与 RARLAB unrar 同一水平**（398 ms vs 368 ms，差约 8%，在噪声范围内）。
- **ZIP**：大文件略慢于 `ditto`（297 ms vs 147 ms），但 5000 个小文件时 7zz 反而快一倍（476 ms vs 1048 ms）。
- 错误密码不会「炸进程」，退出码规范：0 成功 / 1 警告 / 2 致命 / 7 命令行 / 8 内存不足 / 255 用户中止。

**许可证（重点）**

- 大部分代码：GNU LGPL 2.1+；部分：BSD-3 / BSD-2。
- RAR 解码部分：LGPL + **unRAR license restriction**。
- 允许随任意软件分发（含商业软件），但要求：
  1. 二进制分发时复现 `License.txt` 中的许可信息；
  2. 提供对应源码（或等价的获取方式）；
  3. **不得用 unRAR 源码去实现 RAR 压缩**。
- 我们只做解压、不修改 7-Zip，合规成本低；把 `License.txt` 放进 App 资源并在 `THIRD_PARTY_NOTICES.md` 写明版本、来源、SHA256 即可。
- **不要打包 RARLAB 的 `rar` / `unrar`**：`rar` 明确不允许再分发；7-Zip 已经能读 RAR，没有打包必要（MacRAR 也因此在 1.4 之后移除了 rar）。

**代价**

- 体积 +5.8 MB。
- 需要跟随 7-Zip 的安全更新（见 §6 CVE 部分）。
- 子进程方案需要自己解析进度、处理取消、清理临时文件。

### 2.2 libarchive（macOS 自带 3.7.4）

系统 `bsdtar` 就是 libarchive 3.7.4。README 声称支持 ZIP（含加密）、7-Zip、RAR/RAR5「with some limitations」。

实测下来，**它的限制正好踩中我们的需求**：

| 用例 | 结果 |
| --- | --- |
| 普通 7z | ✅ 可解，但 96 MB 用了 707 ms（7zz 148 ms） |
| 头部加密 7z（`-mhe`） | ❌ `The archive header is encrypted, but currently not supported` |
| 数据加密 7z | ❌ `The file content is encrypted, but currently not supported` |
| 加密 ZIP | ✅ `--passphrase` 可解（错误密码会报 `Incorrect passphrase`，但仍会写出文件） |
| 加密 RAR5 | ⚠️ 只能解出未加密的条目，加密条目报错 |
| RAR 分卷 | ❌ `Truncated RAR file data` |
| 7z/zip 分卷 | ❌ 不识别 `.001` / `.z01` |
| 性能 | 7z 约为 7zz 的 1/4.8；内存只有 2.4 MB（7zz 23.5 MB） |

结论：libarchive 适合「普通 zip/tar」，但**不能作为满足加密 + 分卷要求的唯一引擎**；而既然为了 RAR/加密必须打包 7zz，再维护第二套 libarchive 路径就只剩「省一点 zip 大文件的解压时间」这点收益，不值得。

> 例外：libarchive 的 `hdrcharset` 选项对老编码文件名很有用，见 §3.3 的 GBK 兜底。

### 2.3 XADMaster / The Unarchiver 引擎

- 原生 Objective-C，LGPL 2.1；支持 ZIP、TAR、7z、RAR/RAR5、分卷（README 明确「supports split archives for certain formats, like RAR」）。
- 源码里确实有 `XAD7ZipAESHandle`、`XADRARAESHandle`、`XADWinZipAESHandle`、`XADRAR5Parser`，加密覆盖完整。
- 最大优势：**文件名编码自动检测**（Mozilla UniversalDetector），对老 GBK/Shift-JIS 归档比 7-Zip 强。
- 最大问题：**构建体系是 Xcode 工程**（macOS 只有 `.xcodeproj`，Linux/FreeBSD/Windows 才有 Makefile）。本机只有 CLT、没有 Xcode，无法 `xcodebuild`；手工用 clang 编 ~200 个 `.m` 文件 + UniversalDetector + libxad/lzma/PPMd/wavpack 依赖，成本高且易碎。
- 性能未实测；其 7z LZMA2 解码没有 7-Zip 的成熟多线程实现，预期不占优。
- 如果做静态链接进 MIT 项目，还要满足 LGPL 的「可重链接」义务（提供 object 文件或动态库），比「独立进程 + 未修改二进制」复杂。

结论：**不作为主引擎**；如果后续 GBK/RAR4 文件名成为 P0，再评估引入 `unar`（或只引入其编码探测模块）。

### 2.4 其他

| 方案 | 结论 |
| --- | --- |
| **SWCompression**（MIT，纯 Swift） | 不支持 RAR；7z 明确 `encryptionNotSupported`；性能规划还写着「Performance...」。直接排除 |
| **UnrarKit**（RAR only） | 基于 unrar 5.8.1（2020 年），只读 RAR，不管 ZIP/7z；排除 |
| **系统 `ditto` / Archive Utility** | 只处理 ZIP，不支持 RAR/7z，不支持密码（AES），不支持分卷；可作为普通 ZIP 的备选，但无进度/取消，排除 |
| **Homebrew 的 `sevenzip` / 用户自装** | 不能要求用户预装；App 必须自带引擎，否则「开箱即用」不成立 |

### 2.5 总表

| 维度 | 7zz 26.06 | libarchive 3.7.4 | XADMaster | SWCompression | UnrarKit |
| --- | --- | --- | --- | --- | --- |
| ZIP | ✅ | ✅ | ✅ | ✅ | ❌ |
| 7z | ✅ | ✅（无加密） | ✅ | ✅（无加密） | ❌ |
| RAR/RAR5 | ✅ | ⚠️ 有限 | ✅ | ❌ | ✅ |
| 加密 ZIP/7z/RAR | ✅ 全部 | ❌ 7z / ⚠️ RAR | ✅ | ❌ | ✅ RAR |
| 分卷 | ✅ 全部 | ❌ | ⚠️ 部分 | ❌ | ✅ RAR |
| 性能 | ★★★★★ | ★★☆ | 未测 | ★☆ | ★★★ |
| 集成成本 | 低（子进程） | 中（C API） | 高（Xcode/编译） | 低（SPM） | 中 |
| 许可证 | LGPL + unRAR | BSD-2 | LGPL-2.1 | MIT | unRAR |
| 适合本项目 | **✅** | ❌ | ⚠️ 备选 | ❌ | ❌ |

---

## 3. 实测记录

### 3.1 环境与数据

- 机器：Apple M1 / 16 GB / 8 核，macOS 27.2.1，Swift 6.4.2，CLT-only。
- 测试数据：41 个文件、96.2 MiB（含一个 20 MiB 不可压缩 blob）。
- 归档：`bench.7z`（LZMA2:18 solid，35.2 MB）、`bench.zip`（Deflate，33.9 MB）、`rar_enc.rar`（RAR5，37.1 MB）。
- 小文件集：5000 个 1 行文本文件（zip 741 KB / 7z 33 KB）。
- 方法：每个用例 5 次，删目标目录后重跑，取中位数；**缓存已热**，数字用于相对比较，不是磁盘极限值。

### 3.2 性能

| 用例 | 引擎 | 中位数 | 备注 |
| --- | --- | ---: | --- |
| 96 MB 7z | 7zz | **148 ms** | user 0.56 s → 多线程 |
| 96 MB 7z | bsdtar (libarchive) | 707 ms | 4.8× 慢 |
| 96 MB zip | 7zz | 297 ms | — |
| 96 MB zip | ditto | 147 ms | 大文件快约 2× |
| 96 MB zip | bsdtar | ~241 ms | 与 7zz 接近 |
| 96 MB rar | 7zz | 398 ms | — |
| 96 MB rar | unrar | 368 ms | 7zz 慢约 8% |
| 5000 小文件 zip | 7zz | **476 ms** | — |
| 5000 小文件 zip | ditto | 1048 ms | 7zz 快 2.2× |
| 5000 小文件 7z | 7zz | 421 ms | bsdtar 499 ms |

内存（RSS）：

| 用例 | 7zz | 对照 |
| --- | ---: | ---: |
| 96 MB 7z | 23.5 MB | bsdtar 2.4 MB |
| 96 MB zip | 4.4 MB | ditto 2.1 MB |

7z 的内存主要来自 LZMA2 字典，属于格式固有成本；对常见 32–64 MB 字典的归档，RSS 通常在几十 MB 量级，不影响「常驻 <25 MB」的现状（解压是短时任务）。

### 3.3 行为与坑（全部实测）

#### ① 密码：走 stdin，不走 argv

- 不传 `-p` 时，`7zz` 会打印 `Enter password:` 并从 **stdin** 读取一行；用管道喂密码可正常工作（7z / zip / rar / 文件名加密均验证）。
- 传 `-p`（单独一个，无值）= **空密码且不提示**，可安全用于「探测是否加密」。
- 传 `-p{password}` 也能用，但密码会出现在 `ps` / Activity Monitor 的进程参数里，**不推荐**。
- 中文密码、带空格密码均验证通过。
- 错误密码退出码为 2，错误文本包括：
  - `Cannot open encrypted archive. Wrong password?`（头加密）
  - `Data Error in encrypted file. Wrong password?`（7z 数据加密）
  - `Wrong password`（zip / rar）

#### ② 密码错误会留下 0 字节文件

| 归档 | 错误密码后的落盘 |
| --- | --- |
| 7z（数据加密） | 0 个文件 |
| ZIP（AES） | 41 个 **0 字节**文件 |
| RAR5 | 41 个 **0 字节**文件 |

→ 直接解压到用户目标目录会留下垃圾，甚至覆盖同名文件。**必须先解压到同卷临时目录，成功后再移动到目标**；失败/取消直接删临时目录。

#### ③ 分卷必须从第一卷开始

| 选中的卷 | 结果 |
| --- | --- |
| `.7z.001` | ✅ |
| `.7z.002` | ❌ exit 2 |
| `rar.part01.rar` | ✅ |
| `rar.part02.rar` | ❌ exit 2 |
| `zip.z01` / `zip.z02` / `zip.zip` | ✅（7zz 会自己找齐） |
| `zip.001` | ✅ |

→ 在进入引擎前做「首卷归一化」：`.partNN.rar` → `.part01.rar`，`.rNN` → `.rar`，`.NNN` → `.001`，`.zNN` → `.z01`；多选时去重成一个任务。缺卷时报 `Unexpected end of archive`，转成「缺少第 N 卷」的提示。

#### ④ `tar.gz` 不能用一条 `7zz x`

`7zz x foo.tar.gz` 只会解出外层的 `foo.tar`，不会继续解 tar。正确做法是两段管道：

```bash
7zz x -so foo.tar.gz | 7zz x -si -ttar -o<dest>
```

（MacRAR 也是这么做的。）如果首版只承诺 zip/rar/7z，可以先不处理；但既然引擎免费支持，建议顺手支持 tar 系列。

#### ⑤ 路径安全：7zz 自己会消毒，但仍要二次校验

实测恶意样本：

| 样本 | 结果 |
| --- | --- |
| `../../evil.txt` | 被重写为输出目录内的 `evil.txt`，没有逃逸 |
| `/tmp/abs-evil.txt` | 被重写为输出目录内的 `tmp/abs-evil.txt` |
| 符号链接 `link -> /tmp` + `link/pwn.txt` | 符号链接目标被改写为输出目录内路径，越界写入失败 |
| 7z 内的绝对符号链接 | 同样被改写为输出目录内路径 |

→ 7-Zip 26.06 已修复历史上的 symlink 路径穿越（CVE-2025-11001/11002），但仍建议在解压前解析列表，遇到 `..` / 绝对路径 / 可疑符号链接直接拒绝（defense in depth），不要只依赖引擎。

#### ⑥ 编码：老 GBK 文件名是最大中文坑

构造一个 GBK 编码文件名的 ZIP（无 UTF-8 标志位）：

- `7zz l` 显示为 `￾￰￾ￄ…`（乱码，且 `-mcp=936` 对读取无效）。
- 设置 `LC_ALL=zh_CN.GBK` 后，**列表输出**会变成 GBK 字节（转码后正确），但**解压落盘失败**：`Illegal byte sequence`（APFS 要求 UTF-8 文件名）。
- `bsdtar --options hdrcharset=CP936 -xf gbk.zip` **能正确解出 `中文资料.txt`**（系统 libarchive 的 C API 支持 `hdrcharset`；RAR reader 也支持该选项）。

结论：

- 现代 ZIP/RAR5（UTF-8 标志 / Unicode 文件名）没问题；
- 老 RAR4 / GBK ZIP 需要兜底。建议 P1 做「检测到乱码 → 用 `bsdtar --options hdrcharset=GB18030/CP936` 解 ZIP（未加密、非分卷）」，或在设置里提供「文件名编码」选项；RAR4 + 加密 + GBK 的组合是边缘情况，单独评估。

#### ⑦ 其他实测结论

- `7zz` 解压到含空格/中文的目录正常。
- `7zz` 的进度输出用 `\b` 回退覆盖，需要按「最后一段」解析；`-bsp1` 给百分比，`-bb1` 给文件名。
- **AppleDouble / `__MACOSX`**：7zz 会当普通文件解出来；建议默认 `-xr!__MACOSX -xr!._*`（MacRAR 的做法），或在设置里给开关。
- 官方二进制未签名；打包时要先签 `7zz` 再签 App。
- `lipo` 合成官方 arm64 + x64 可运行；`make bundle` 现有 ad-hoc 流程兼容。
- 从源码构建也验证过：`make -f makefile.gcc CC=clang CXX=clang++` 约 11 s（arm64）；x86_64 交叉编译约 11 s（无 NASM，缺 x64 汇编优化）。官方二进制性能更好，建议直接用官方包。

---

## 4. 推荐架构（ClipStats 内）

### 4.1 总体结构

```text
访达右键 / 菜单栏 / 拖拽
        │
        ▼
FinderSync.appex（沙盒，只读）
        │  clipstats://extract?path=…&mode=here|folder|ask
        ▼
FinderBridge（主 App，非沙盒）
        │
        ▼
ArchiveCoordinator（主线程，串行任务队列）
   ├─ ArchiveFormats   扩展名 / 分卷首卷归一化 / 归档名推导
   ├─ ArchiveProbe     7zz l -slt -p → ArchiveInfo（流式解析）
   ├─ ArchivePasswordPanel   密码输入 / 错误重试
   ├─ ArchiveProgressPanel   百分比 / 当前文件 / 取消
   └─ ArchiveJob       Process + Pipe + stdin 密码
        └─ 临时目录解压 → 校验 → 移入目标 → quarantine → HUD
```

### 4.2 新文件建议

| 文件 | 职责 | 预估 |
| --- | --- | --- |
| `Sources/Archive/ArchiveFormats.swift` | 扩展名白名单、分卷识别、首卷归一化、归档名 → 目标文件夹名 | ~150 行 |
| `Sources/Archive/ArchiveProbe.swift` | `7zz l -slt` 流式解析：Type/Solid/Volumes、Entry、Encrypted、top-level、总大小、unsafe path | ~250 行 |
| `Sources/Archive/ArchiveJob.swift` | 子进程封装、stdin 密码、`\b` 进度解析、取消、退出码映射 | ~300 行 |
| `Sources/Archive/ArchiveExtractor.swift` | probe→密码→临时目录→解压→移动→quarantine→reveal 编排 | ~300 行 |
| `Sources/Archive/ArchiveSafety.swift` | 路径校验、Apple 元数据过滤、quarantine 传播、磁盘空间检查 | ~150 行 |
| `Sources/UI/ArchiveProgressPanel.swift` | 液态玻璃进度窗（可取消） | ~250 行 |
| `Sources/UI/ArchivePasswordPanel.swift` | 密码输入（SecureField，错误重试） | ~180 行 |
| `scripts/fetch-7zip.sh` | 按版本 + SHA256 下载 arm64/x64、lipo、chmod、清理 xattr | ~80 行 |
| `Resources/7zip-license.txt` | 7-Zip 许可证（随包分发） | 由脚本拷贝 |

需要改的现有文件：

- `Sources/FinderExt/FinderExt.swift`：新增「解压到当前文件夹 / 解压到同名文件夹 / 解压到…」菜单项与 tag。
- `Sources/App/FinderBridge.swift`：新增 `extract` URL host 分发。
- `Sources/App/AppDelegate.swift`：持有 `ArchiveCoordinator`，与其他面板互斥，菜单栏加「解压压缩包…」。
- `Sources/Support/Settings.swift`：新增解压偏好（带默认值与 `normalize()` 夹取）。
- `Sources/UI/SettingsView.swift` / `SettingsViewModel.swift`：新增「压缩包」页签或「集成」页内分区。
- `Makefile` / `scripts/package.sh`：拷贝 `7zz` + license，**先签 helper 再签 App**，校验 universal。
- `.github/workflows/build.yml` / `release.yml`：构建前执行 `./scripts/fetch-7zip.sh`。
- `THIRD_PARTY_NOTICES.md` / `README.md` / `README_EN.md`：第三方组件、功能说明、体积变化。

### 4.3 解压流程（关键设计）

1. **归一化**：识别分卷并定位第一卷；多选去重；校验文件可读。
2. **探测**：`7zz l -slt -p -- <archive>`（`-p` = 空密码，不提示）。
   - 头加密 → 弹密码 → 重新探测；
   - 数据加密（`Encrypted = +`）→ 标记「需要密码」；
   - 收集 top-level 名称、总解压大小、是否含不安全路径。
3. **目标与冲突**：
   - `here`：归档所在目录；`folder`：`<归档名>/`；`ask`：`NSOpenPanel`。
   - 只检查 top-level 冲突（与 MacRAR 一致），弹「覆盖 / 自动重命名 / 跳过 / 取消」。
   - 用 `volumeAvailableCapacityForImportantUsage` 检查剩余空间。
4. **解压到临时目录**（与目标同卷）：
   - 参数：`x -y -bsp1 -bb1 -aoa -xr!__MACOSX -xr!._* -o<temp> -- <archive>`；
   - 需要密码时**不传 `-p`**，把密码 + `\n` 写入 stdin；不需要密码时传 `-p`（空密码，避免任何提示）。
   - `LANG=en_US.UTF-8` / `LC_ALL=en_US.UTF-8` 固定输出语言，便于解析。
5. **落位**：
   - 成功后把 top-level 项按冲突策略移入目标（同卷 rename，跨卷才 copy）；
   - 把归档的 `com.apple.quarantine` 传播给新写出的顶层项及子树（否则解出的 App/脚本可能绕过 Gatekeeper）；
   - 删除临时目录。
6. **失败 / 取消 / 密码错误**：删除临时目录；密码错误回到第 2 步重试；退出码映射成中文提示。
7. **完成**：HUD「已解压到 …」，可选在 Finder 中显示；绝不自动打开解出的文件。

### 4.4 密码与安全

- 密码只存在于内存与 stdin；**禁止**拼进命令行参数、日志、诊断输出。
- 密码框用 `SecureField`，错误时保留焦点并显示「密码错误，请重试」；取消即清空。
- 默认**不写 Keychain**（与 ClipStats「零遥测、本地优先」一致）；如需要，P1 再提供「记住本次会话」/可选 Keychain。
- 不实现任何破解/字典/暴力逻辑，只做用户输入密码的透传。
- 临时目录权限 `0700`；退出时清理；异常崩溃残留可在下次启动时清扫。
- 解压前拒绝 `..` / 绝对路径 / 可疑符号链接；不自动执行解出的任何内容。
- 7-Zip 版本固定并校验 SHA256；建立 CVE 跟进（见 §6）。

### 4.5 进度与 UI

- 短任务（<1.5 s）只显示 HUD，不弹窗，避免闪烁。
- 长任务显示玻璃进度窗：总百分比、当前文件、已用时、估算剩余、取消按钮；完成后可「在 Finder 中显示」。
- 7zz 的百分比是归档级；对无法给出百分比的管道（tar.gz），退化为「已处理文件数 / 总数」。
- 进度解析要处理 `\b` 覆盖：只取每行最后一个片段；日志里去掉重复百分比。
- 密码窗与进度窗都复用现有 `NSPanel` + `PanelPresentation` + `LiquidGlass` 模式，保持视觉一致。

### 4.6 设置项建议

| 设置 | 默认 | 说明 |
| --- | --- | --- |
| 解压位置 | 当前文件夹 | 可选「同名文件夹」「每次询问」 |
| 冲突处理 | 询问 | 可选「自动重命名」「覆盖」「跳过」 |
| 完成后在 Finder 中显示 | 开 | — |
| 跳过 `__MACOSX` / `._*` | 开 | 保持目录干净 |
| 记住密码（仅本次会话） | 关 | 不写 Keychain |
| 文件名编码（P1） | 自动 | 自动 / UTF-8 / GB18030 |

页签位置：现有 7 个页签（状态栏/外观/刷新频率/剪贴板/快捷键/集成/关于），760 pt 宽下再加一个「压缩包」页签可能偏挤；建议先做成「集成」页里的一个分区，或把「集成」改名「集成与解压」。这一点需要产品拍板。

### 4.7 与现有功能的联动

- **访达右键**（P0）：复用现有 FinderSync 扩展与 `clipstats://` 桥，不新增扩展。
- **剪贴板文件条目**（P1）：当剪贴板里是归档文件路径时，在文件条目旁显示「解压」按钮（`ClipboardPanelView` + model 回调）。
- **拖到状态栏**（P2）：`StatusItemView` 注册拖拽类型，落盘路径后走同一 coordinator。
- **菜单栏菜单**（P0）：加「解压压缩包…」，`NSOpenPanel` 选文件。
- **批量**：多选归档 → 队列串行；进度窗显示「第 2/5 个」。

---

## 5. 工作量与里程碑

> 按「先文档 → 实现 → 两个 subAgent 代码审查 → 用户自测」的既有节奏估算；不含真机功能测试。

| 阶段 | 内容 | 预估 |
| --- | --- | --- |
| P0-1 | `fetch-7zip.sh`、Makefile/package/CI、签名、许可证与 notices | 0.5–1 天 |
| P0-2 | `ArchiveFormats` / `ArchiveProbe` / `ArchiveJob`（含密码 stdin、进度、取消、退出码） | 2–3 天 |
| P0-3 | `ArchiveExtractor`（临时目录、冲突、quarantine、错误映射） | 1.5–2 天 |
| P0-4 | Finder 菜单 + 密码/进度面板 + 设置 + 菜单栏入口 | 2–2.5 天 |
| P0-5 | 样本/自测脚本/README/截图 | 1–1.5 天 |
| **P0 合计** | ZIP/7z/RAR + 加密 + 分卷 + Finder 右键 + 进度/密码 | **约 7–10 个工作日** |
| P1 | GBK 编码兜底、剪贴板入口、拖拽、ETA/速度、Keychain、批量 UI | +3–4 天 |
| P2 | 压缩包内容浏览 / 选择性解压 / 完整性测试 / 创建 zip·7z / ISO·DMG | +5–8 天 |

> 如果只做「最小可用」：不做浏览、不做创建、不做编码兜底，P0 可以在约 6–8 天完成。

---

## 6. 风险与对策

| 风险 | 影响 | 对策 |
| --- | --- | --- |
| 7-Zip CVE 频发 | 恶意归档可打穿解析器 | 固定最新 26.06；建立季度/紧急更新流程；发布前跑恶意样本；不自动打开解出内容 |
| LGPL / unRAR 合规 | 法律风险 | 附完整 `License.txt`；THIRD_PARTY 写明版本/来源/SHA256；提供源码获取方式；不实现 RAR 压缩 |
| 体积 +5.8 MB | 与「极致轻量」定位冲突 | 接受（总量仍 ~12 MB）；发布说明中明确；不引入第二套引擎 |
| 老 GBK 文件名 | 中文用户看到乱码 | P1 加 `bsdtar --options hdrcharset` 兜底 / 编码设置；先收集真实样本 |
| 密码错误留下 0 字节文件 | 污染目标目录 | 临时目录 + 成功后再移动；失败清理 |
| 分卷选错卷 | 解压失败 | 首卷归一化 + 缺卷友好提示 |
| `tar.gz` 只解外层 | 用户以为解压失败 | 两段管道，或首版不承诺 tar 系列 |
| 磁盘空间不足 | 解压到一半失败 | 探测总大小 + 剩余空间预检；临时目录失败清理 |
| 取消后残留 | 磁盘垃圾 | `terminate()` → 等待 → 强杀；清理临时目录；启动时清扫 |
| 受保护目录 TCC | 首次写入桌面/文稿/下载被拦 | 复用现有 Finder 授权引导；错误文案指向「系统设置 › 隐私与安全性」 |
| 后续要公证/上架 | 沙盒禁止启动外部可执行文件 | 目前是 ad-hoc + 非沙盒；若未来上架，需要重做 helper 方案（App Store 版不可行） |
| 解出的 App 绕过 Gatekeeper | 安全风险 | 传播 `com.apple.quarantine`；不自动打开 |
| 内存占用（大字典 7z） | 短时峰值高 | 记录并提示；不限制用户；必要时 `-mmt` 降并发 |

---

## 7. 可参考的项目（站在巨人肩膀上）

| 项目 | 许可证 | 引擎 | 可借鉴 | 注意 |
| --- | --- | --- | --- | --- |
| [MacRAR](https://github.com/mstcvk/MacRAR) | MIT | 内置 7zz | **最接近的参照**：`RarEngine.swift` 的进程封装、`-slt` 解析、`\b` 进度、密码重试、分卷归一化、quarantine 传播、CLT-only 构建 | 它用 `-p{password}` 走 argv，我们可以改成 stdin；它的 universal 声明与 `fetch-tools.sh` 只下 arm64 有出入，我们做双架构 |
| [OpenZip](https://github.com/whereteam/openzip) | GPL-3.0 | libarchive + 可选 7zz | 错误文案、Finder 扩展、密码 ZIP 的 UX | **GPL 代码不能抄进 MIT 项目**，只做行为参考 |
| [7GUI](https://github.com/Ozanelon/7GUI) | MIT | Homebrew 7zz + rar | 简洁的 SwiftUI 结构、Keychain 密码、完整性测试入口 | 依赖用户装 brew，不符合开箱即用 |
| [Keka](https://github.com/aonez/Keka) | 仓库以 issue/wiki 为主 | 7-Zip/unrar | macOS 解压工具的交互与格式设置 | 不适合直接复用代码 |
| [PeaZip](https://peazip.github.io/peazip-macos.html) | LGPL | 官方 7zz | 非 Windows 平台嵌入 7zz 的方式 | 大型 Qt 应用，仅参考 |
| [The Unarchiver / XADMaster](https://github.com/MacPaw/XADMaster) | LGPL-2.1 | 自研 | 文件名编码检测、RAR5/7z AES 覆盖 | Xcode 工程 + LGPL 静态链接成本，暂不采用 |
| [libarchive](https://github.com/libarchive/libarchive) | BSD-2 | 自研 | 格式支持矩阵、`hdrcharset` 兜底 | 加密 7z/分卷不行，不能当主引擎 |
| [SWCompression](https://github.com/tsolomko/SWCompression) | MIT | 纯 Swift | 纯 Swift 的 API 设计 | 无 RAR、无加密 |
| [UnrarKit](https://github.com/abbeycode/UnrarKit) | unRAR | unrar 5.8.1 | RAR 读取 API | 版本老、只管 RAR |

**建议**：以 MacRAR 的工程结构为蓝本（MIT，可借鉴并注明来源），但按 ClipStats 的代码风格重写；不要直接复制 GPL 项目（OpenZip）代码。

---

## 8. 需要你拍板的点

1. **入口**：只做访达右键，还是也要剪贴板文件条目 / 拖到状态栏 / 菜单栏菜单？（P0 建议：访达右键 + 菜单栏菜单）
2. **默认解压位置**：当前文件夹 / 同名文件夹 / 每次询问？（建议：当前文件夹，可在设置改）
3. **冲突策略**：询问 / 自动重命名 / 覆盖 / 跳过？（建议：询问；Finder 快速操作用自动重命名）
4. **范围**：只做解压，还是要「浏览压缩包内容 + 选择性解压」？后者大约 +5–8 天。
5. **GBK 老文件名**：是否列为 P0？（若是，需要加 `bsdtar` 兜底或编码设置；否则先记录为已知限制）
6. **体积与许可**：接受 App +5.8 MB 并附带 LGPL/unRAR 声明吗？
7. ~~版本与流程：v3.1.0？~~ **已确认：v3.2.0，只做解压。**

---

## 附录 A：7zz 26.06 关键能力（`7zz i` 实测）

```text
7z       读/写   加密 7zAES      分卷 .001
zip      读/写   加密 AES256CBC   分卷 z01 / .zip.001
Rar      读      加密 Rar3/Rar5   分卷 rar/r00
Rar5     读      加密 Rar5        分卷 .partN.rar
tar      读/写
gzip     读/写
bzip2    读/写
xz       读/写
zstd     读
Split    读      .001
```

## 附录 B：关键命令与退出码

```bash
# 列表（空密码，不提示）
7zz l -slt -p -- archive.7z

# 解压（需要密码时从 stdin 读）
printf '%s\n' "$password" | 7zz x -y -bsp1 -bb1 -aoa -o/tmp/out -- archive.7z

# 不需要密码时：-p 单独使用 = 空密码，不会提示
7zz x -y -bsp1 -bb1 -aoa -p -o/tmp/out -- archive.7z

# tar.gz：两段管道
7zz x -so archive.tar.gz | 7zz x -si -ttar -o/tmp/out

# 退出码
0 成功 / 1 警告 / 2 致命 / 7 命令行 / 8 内存不足 / 255 用户中止
```

## 附录 C：许可证要点

- 7-Zip 26.06：大部分 LGPL-2.1+；部分 BSD-3/BSD-2；RAR 解码带 unRAR restriction。
- 二进制分发需复现 `License.txt` 的许可信息；提供源码（或获取方式）。
- unRAR 源码不得用于实现 RAR 压缩；我们只解压，合规。
- 不要把 RARLAB `rar` 打进包（不可再分发）；7-Zip 已覆盖 RAR 读取。

## 附录 D：版本与校验和（2026-12-13）

| 文件 | SHA256 |
| --- | --- |
| `7z2606-mac.tar.xz`（arm64） | `b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd` |
| `7z2606-mac-x64.tar.xz` | `3af68b124052da7fc2a246c96b0bea6a68bfee389baa788f4cead1a133445586` |
| `7z2606-src.tar.xz` | `a4e374c8f864f51df48c2cfd0e1413ec3b2ea030deae852d6a655402ebb61ac4` |

下载地址：

- https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac.tar.xz
- https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac-x64.tar.xz
- https://github.com/ip7z/7zip/releases/download/26.06/7z2606-src.tar.xz

> 注：本调研所有临时下载、解压样本与参考仓库均在 `/tmp` 和 `research/`（已 gitignore）中，未修改项目源码。
