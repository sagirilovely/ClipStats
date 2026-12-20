# 区域截图与悬浮贴图技术文档

本文记录 ClipStats 区域截图、就地标注与悬浮贴图（Pin）子系统的架构、坐标体系与系统权限设计。

## 1. 模块组成

| 文件 | 职责 |
| :--- | :--- |
| `Sources/Screenshot/ScreenCaptureEngine.swift` | 基于 `ScreenCaptureKit` 的多屏并发原分辨率抓帧（macOS 14+ 用 `SCScreenshotManager.captureImage`，macOS 13 降级为 `SCStream` 单帧抓取），以及基于 `CGWindowListCopyWindowInfo` 的前到后 Z-order 窗口边界采集与 `O(1)` 像素取色缓存。 |
| `Sources/Screenshot/ScreenshotOverlayWindow.swift` | 每块显示器独立的 `.screenSaver` 级无边框全屏冻结层（`ScreenshotOverlayPanel`）、选区状态机（自由框选 / 窗口吸附 / 8 手柄调整 / 方向键微调）、`11×11` 像素放大镜与取色器（按 `C` 复制 HEX）、就地 Liquid Glass 悬浮工具条。 |
| `Sources/Screenshot/PinnedImageWindow.swift` | 独立的 `.floating` 级无边框悬浮贴图窗口（`PinnedImageWindowController`），支持同时钉多张、任意拖动、滚轮/捏合缩放（20%–500%）、`⌥+滚轮` 调透明度（20%–100%）、双击折叠缩略图、90° 旋转、多桌面空间跟随，以及外挂子窗口工具条进行**二次继续标注**。 |
| `Sources/Screenshot/ScreenshotCoordinator.swift` | 全局单例调度：录屏权限预检与引导、多屏会话互斥、裁剪图与标注合成复制、静默保存至默认目录（默认 `~/Pictures/ClipStats`）与另存为、剪贴板图片一键钉屏（含剪贴板历史条目钉屏）。 |
| `Sources/Support/GlobalHotKey.swift` | 升级为多槽位 Carbon `RegisterEventHotKey` 注册器（`HotKeySlot`: 剪贴板面板 `⌥⌘V` / 区域截图 `⌥A` / 剪贴板贴图 `⌥⌘P`），无需辅助功能权限。 |
| `Sources/ImageViewer/ImageAnnotationModels.swift` | 扩展矢量标注引擎新增 **序号标记（`.step`）**：单击放置自动递增圆形徽章，拖拽拉出带指向尖角的序号气泡；截图、贴图二次标注与图片查看器三方共用同一渲染与导出内核。 |

## 2. 坐标体系与无失真标注

- **冻结画布坐标**：`ScreenshotOverlayCanvasView` 使用 `isFlipped = true`（左上角为原点），与 `CGImage` 像素坐标系方向完全一致。
- **窗口边界转换**：`CGWindowListCopyWindowInfo` 返回主屏左上角原点的 CoreGraphics 全局坐标，经主屏高度换算为 AppKit 全局坐标（左下角原点），再相对各显示器的 `screenFrame` 转为局部 flipped 坐标。
- **标注坐标不变性**：截图遮罩内的标注以「整屏原图左上角像素坐标」记录；用户在标注后若继续拉伸选区手柄，已有标注不会漂移或拉伸变形。导出、复制或钉住时统一按裁剪像素矩形 `(-px, -py)` 平移至裁剪图局部坐标系。
- **贴图旋转对齐**：`PinnedImageCanvasView` 通过 `imageToViewTransform()`（覆盖 `0° / 90° / 180° / 270°` 顺时针旋转）统一驱动底图与矢量标注渲染，并在逆变换后处理鼠标绘制与命中检测，保证旋转后仍可精确二次标注。

## 3. 权限与隐私

- **录屏与系统录音权限**：`ScreenCaptureKit` 依赖系统 TCC 录屏权限。首次触发时通过 `CGPreflightScreenCaptureAccess()` / `CGRequestScreenCaptureAccess()` 检测并引导用户前往 `系统设置 › 隐私与安全性 › 录屏与系统录音`。
- **零辅助功能权限**：全部三个全局快捷键均走 Carbon `RegisterEventHotKey`，不申请 `Accessibility`。
- **全本地处理**：所有屏幕帧仅在内存中存活于截图会话期间，关闭遮罩立即释放；静默保存仅写入用户配置的本地目录。
