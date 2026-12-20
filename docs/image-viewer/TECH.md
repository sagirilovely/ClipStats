# 高性能图片查看器 · 技术方案

> 状态：**已实现**
> 目标：替代 macOS 系统「预览 (Preview)」作为日常看图工具，解决 40MB+ 超高清大图打不开/卡顿问题，提供丝滑缩放与轻量标注。

---

## 1. 产品决策与交互

| 决策 | 实现 |
| --- | --- |
| 打开方式 | `Info.plist` 注册 `CFBundleDocumentTypes`（`LSHandlerRank = Alternate`），支持访达「打开方式」/ 双击打开、访达右键「查看图片」、以及设置页一键设为默认看图应用 |
| 窗口模式 | **默认多窗口独立打开**（方便多图并排对比），支持在「设置 → 集成」中切换为单窗口复用 |
| 滚轮行为 | 默认开启**纯滚轮光标焦点缩放**（`⌘ + 滚轮` 上下滚动、`⇧ + 滚轮` 左右滚动），可在「设置 → 集成」切换回传统滚轮平移 + `⌘ + 滚轮` 缩放；触控板双指捏合与独立横向滚轮始终可用 |
| Dock 与 `⌘Tab` | 有看图窗口打开时临时切换为 `.regular`（显示 Dock 图标与标准菜单栏，支持 `⌘Tab` 切换）；全部关闭后自动恢复纯菜单栏 `.accessory` 模式 |
| 保存策略 | 标注/旋转后 `⌘S` **默认另存为副本**（支持选格式 PNG/JPEG/HEIC/TIFF 与原始/8K/4K 尺寸上限），同时提供带二次确认的「覆盖原图」（同卷临时文件原子替换） |

---

## 2. 40MB+ 超大图高性能渲染架构

系统「预览」在打开 40MB–200MB（如 `12,000 × 12,000` 或 16-bit TIFF/PNG）图片时容易卡死或失败，核心原因是解码后位图可达 500MB–3GB 且容易撞上 Metal 2D 单纹理 **`16,384 px`** 硬上限。

ClipStats 采用 **两阶段解码 + 分级瓦片渲染**：

1. **阶段 0（零像素元数据探测，< 2ms）**
   - `CGImageSourceCreateWithURL` + `CGImageSourceCopyPropertiesAtIndex` 读取宽高、EXIF 方向、位深、色彩空间、帧数，零内存解码开销。
2. **阶段 1（屏幕级预览秒开，50–150ms，内存 ≤ 40MB）**
   - 后台调用 `CGImageSourceCreateThumbnailAtIndex`（自动应用 EXIF 方向）生成 2560–4096px 预览图。
   - 浏览同目录时，后台仅预加载前后 2 张的屏幕级预览图，实现 `←` / `→` 零延迟翻页。
3. **阶段 2（按需高清瓦片渲染）**
   - **常规图**（长边 ≤ 8192px 且解码 ≤ 64MB）：单 `CALayer` 直接呈现全分辨率图像。
   - **超大图**（长边 > 8192px 或解码 > 64MB）：底层常驻阶段 1 预览层（缩放拖拽永不白屏），顶层叠加自定义 `CATiledLayer`（`fadeDuration = 0`，`512×512` 瓦片），在后台线程按可见区域零拷贝裁剪 `CGImage.cropping(to:)` 绘制，彻底绕过 `16,384 px` 纹理上限；16-bit / CMYK 图在显示阶段归一化为 8-bit Display P3 / sRGB，内存减半。
4. **内存预算与回收**
   - 预览图 LRU 上限 180MB；超大图全分辨率缓存仅保留当前活跃张，切图或关闭窗口立即释放，并监听 `DispatchSource.makeMemoryPressureSource` 主动回收。

---

## 3. 格式支持（零第三方依赖）

- **ImageIO 原生**：JPEG、PNG/APNG、HEIC/HEIF、WebP、GIF、TIFF（含 16-bit 与多页）、BMP、AVIF、ICO、ICNS、PSD 合成层、OpenEXR、JPEG 2000、TGA。
- **动图（GIF / Animated WebP / APNG）**：`ImageAnimationPlayer` 流式环形预解前方 3 帧，支持 `Space` 暂停/播放与逐帧步进。
- **SVG（`.svg` / `.svgz`）**：惰性加载禁用 JS 且阻断外网请求的安全 `WKWebView`，支持矢量无损缩放。
- **相机 RAW（DNG / CR2 / CR3 / NEF / ARW / RAF / ORF / RW2 等）**：先读内嵌 JPEG 预览图 50ms 秒开，支持一键切换 `CIRAWFilter` 完整 RAW 解码。

---

## 4. 非破坏性矢量标注与防 OOM 导出

- **工具**：箭头、矩形、椭圆、画笔、荧光笔（`.multiply` 半透明叠加）、文字（带自适应可读背板）、马赛克（`CIPixellate`）、高斯模糊（`CIGaussianBlur`），支持 7 色、3 档自适应粗细、点击选中拖拽、删除与无限 `⌘Z` / `⌘⇧Z` 撤销重做。
- **坐标体系**：全部以原图像素坐标（左上角原点）存储，缩放无损。
- **防 OOM 导出**：常规图使用 `CGContext` 合成；超大图（> 8192px 或 > 256MB）自动切换 Core Image GPU 分块写出管线（`CIContext.writeJPEGRepresentation` / `writePNGRepresentation` / `writeHEIFRepresentation`），峰值内存可控。

---

## 5. 文件结构

| 文件 | 职责 |
| --- | --- |
| `Sources/ImageViewer/ImageFormats.swift` | 支持格式识别与同目录自然排序扫描（主 App 与访达扩展共用） |
| `Sources/ImageViewer/ImageLoader.swift` | 两阶段解码、16-bit/EXIF 归一化、RAW 解码、LRU 缓存与内存压力回收 |
| `Sources/ImageViewer/ImageAnimationPlayer.swift` | GIF / WebP / APNG 流式环形缓冲播放器 |
| `Sources/ImageViewer/ImageAnnotationModels.swift` | 矢量标注数据模型、实时绘制与防 OOM 高清合成导出 |
| `Sources/ImageViewer/ImageViewerCoordinator.swift` | 多/单窗口管理、临时 Dock 图标切换、冷启动队列、一键设默认看图 |
| `Sources/UI/ImageCanvasView.swift` | 居中 `NSScrollView` + `CATiledLayer` + 矢量标注交互层 + 安全 SVG 视图 |
| `Sources/UI/ImageViewerWindow.swift` | Liquid Glass 悬浮工具栏看图窗口、快捷键路由、另存副本/覆盖原图 |
