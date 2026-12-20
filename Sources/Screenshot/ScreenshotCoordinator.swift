import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// MARK: - 截图与贴图全局协调器

final class ScreenshotCoordinator {
    static let shared = ScreenshotCoordinator()

    private static let orientationCIContext = CIContext()

    private var activeSession: ScreenshotOverlaySession?
    private var isCapturing = false
    private var isShowingPermissionAlert = false
    private var pinnedWindows: [UUID: PinnedImageWindowController] = [:]

    private init() {}

    var pinnedCount: Int { pinnedWindows.count }

    /// 启动交互式区域截图（默认 ⌥A 或状态栏菜单触发）
    func startRegionCapture() {
        // 已在截图会话中，再次按快捷键直接忽略，避免重叠抓取自身遮罩
        guard !isCapturing, activeSession == nil else { return }

        if !ScreenCaptureEngine.hasPermission() {
            ScreenCaptureEngine.requestPermission()
            presentPermissionAlert()
            return
        }

        isCapturing = true
        let settings = SettingsStore.shared.settings

        ScreenCaptureEngine.captureAllDisplays { [weak self] result in
            guard let self else { return }
            self.isCapturing = false

            switch result {
            case .failure(let error):
                if case ScreenCaptureError.permissionDenied = error {
                    self.presentPermissionAlert()
                } else {
                    FinderHUD.showFailure(error.localizedDescription)
                }

            case .success(let displays):
                guard !displays.isEmpty else {
                    FinderHUD.showFailure("未检测到可截取的显示器")
                    return
                }
                self.activeSession = ScreenshotOverlaySession(
                    displays: displays,
                    detectWindows: settings.screenshotDetectWindows,
                    showMagnifier: settings.screenshotShowMagnifier,
                    appearance: settings.interfaceAppearance
                ) { [weak self] action in
                    self?.activeSession = nil
                    self?.handleAction(action)
                }
            }
        }
    }

    /// 将当前系统剪贴板里的图片直接钉到屏幕（默认 ⌥⌘P 或菜单触发）
    func pinFromClipboard() {
        let pb = NSPasteboard.general
        if let cgImage = extractCGImage(from: pb) {
            pinCGImage(cgImage)
            return
        }
        FinderHUD.showInfo("剪贴板中没有图片可钉住")
    }

    /// 将剪贴板历史中的某条图片记录直接钉到屏幕
    func pinClipboardItem(_ item: ClipboardStore.Item) {
        guard item.kind == .image,
              let data = ClipboardStore.shared.payload(id: item.id),
              let cgImage = decodeCGImage(from: data) else {
            FinderHUD.showFailure("无法读取该图片记录")
            return
        }
        pinCGImage(cgImage)
    }

    func closeAllPins() {
        let controllers = Array(pinnedWindows.values)
        pinnedWindows.removeAll()
        for ctrl in controllers {
            ctrl.close()
        }
    }

    func cancelActiveSession() {
        activeSession?.cancel()
        activeSession = nil
    }

    func applyAppearance(_ appearance: InterfaceAppearance) {
        for ctrl in pinnedWindows.values {
            ctrl.applyAppearance(appearance)
        }
    }

    // MARK: - 动作处理

    private func handleAction(_ action: ScreenshotAction) {
        switch action {
        case .cancel:
            break

        case .copyColor(let hex):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(hex, forType: .string)
            FinderHUD.showSuccess("已复制色值 \(hex)")

        case .copy(let output):
            guard let composed = compose(output),
                  let pngData = ImageAnnotationRenderer.encodePNGData(composed) else {
                FinderHUD.showFailure("生成截图失败")
                return
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(pngData, forType: .png)
            FinderHUD.showSuccess("截图已复制到剪贴板")

        case .save(let output, let showSavePanel):
            guard let composed = compose(output) else {
                FinderHUD.showFailure("生成截图失败")
                return
            }
            saveComposedImage(composed, showSavePanel: showSavePanel)

        case .pin(let output):
            let settings = SettingsStore.shared.settings
            let controller = PinnedImageWindowController(
                baseImage: output.croppedBaseImage,
                annotations: output.annotations,
                initialScreenRect: output.screenRect,
                backingScale: output.backingScale,
                followAllSpaces: settings.screenshotPinFollowSpaces,
                appearance: settings.interfaceAppearance
            )
            registerAndShow(controller)
        }
    }

    private func compose(_ output: ScreenshotSelectionOutput) -> CGImage? {
        try? ImageAnnotationRenderer.composeCGImage(
            baseImage: output.croppedBaseImage,
            annotations: output.annotations,
            rotationQuarterTurns: 0,
            maxDimension: nil,
            flattenAlphaToWhite: false
        )
    }

    private func pinCGImage(_ cgImage: CGImage) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let scale = max(1.0, screen?.backingScaleFactor ?? 2.0)
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        var width = CGFloat(cgImage.width) / scale
        var height = CGFloat(cgImage.height) / scale
        let maxW = visible.width * 0.65
        let maxH = visible.height * 0.65
        if width > maxW || height > maxH {
            let ratio = min(maxW / max(1, width), maxH / max(1, height))
            width *= ratio
            height *= ratio
        }
        // 仅当最长边极小时等比放大，严格保持细长条图片的真实宽高比
        let longest = max(width, height)
        if longest > 0 && longest < 36 {
            let boost = 36 / longest
            width *= boost
            height *= boost
        }
        let finalW = max(16, width.rounded())
        let finalH = max(16, height.rounded())

        // 多张贴图轻微错开，避免完全重叠
        let offset = CGFloat(pinnedWindows.count % 6) * 24
        let origin = CGPoint(
            x: (visible.midX - finalW * 0.5 + offset).rounded(),
            y: (visible.midY - finalH * 0.5 - offset).rounded()
        )
        let rect = CGRect(origin: origin, size: CGSize(width: finalW, height: finalH))

        let settings = SettingsStore.shared.settings
        let controller = PinnedImageWindowController(
            baseImage: cgImage,
            annotations: [],
            initialScreenRect: rect,
            backingScale: scale,
            followAllSpaces: settings.screenshotPinFollowSpaces,
            appearance: settings.interfaceAppearance
        )
        registerAndShow(controller)
    }

    private func registerAndShow(_ controller: PinnedImageWindowController) {
        pinnedWindows[controller.id] = controller
        controller.onClosed = { [weak self] id in
            self?.pinnedWindows.removeValue(forKey: id)
        }
        controller.onCloseAllRequested = { [weak self] in
            self?.closeAllPins()
        }
        controller.show()
    }

    // MARK: - 静默保存与另存为

    func saveComposedImage(_ image: CGImage, showSavePanel: Bool) {
        let timestamp = Self.filenameFormatter.string(from: Date())
        let defaultName = "ClipStats_\(timestamp).png"

        if showSavePanel {
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSSavePanel()
            panel.title = "保存截图"
            panel.nameFieldStringValue = defaultName
            panel.directoryURL = SettingsStore.shared.settings.resolvedScreenshotSaveDirectory
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.png, .jpeg, .heic]

            let formatPopUp = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 150, height: 26), pullsDown: false)
            let formats: [ImageExportFormat] = [.png, .jpeg, .heic]
            for f in formats { formatPopUp.addItem(withTitle: f.title) }
            let syncTarget = ScreenshotSaveFormatTarget(panel: panel, formats: formats)
            formatPopUp.target = syncTarget
            formatPopUp.action = #selector(ScreenshotSaveFormatTarget.formatChanged(_:))

            let accessory = NSStackView(views: [NSTextField(labelWithString: "格式："), formatPopUp])
            accessory.orientation = .horizontal
            accessory.spacing = 8
            accessory.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            panel.accessoryView = accessory

            let response = withExtendedLifetime(syncTarget) {
                panel.runModal()
            }
            guard response == .OK, let url = panel.url else { return }
            let selectedFormat = formats[max(0, min(formatPopUp.indexOfSelectedItem, formats.count - 1))]
            do {
                let outputImage: CGImage
                if selectedFormat == .jpeg {
                    outputImage = try ImageAnnotationRenderer.composeCGImage(
                        baseImage: image,
                        annotations: [],
                        rotationQuarterTurns: 0,
                        maxDimension: nil,
                        flattenAlphaToWhite: true
                    )
                } else {
                    outputImage = image
                }
                try ImageAnnotationRenderer.writeCGImage(outputImage, format: selectedFormat, quality: 0.92, to: url)
                FinderHUD.showSuccess("已保存：\(url.lastPathComponent)")
            } catch {
                FinderHUD.showFailure("保存截图失败：\(error.localizedDescription)")
            }
            return
        }

        // 静默保存到默认目录
        let dir = SettingsStore.shared.settings.resolvedScreenshotSaveDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let targetURL = uniqueFileURL(in: dir, baseName: "ClipStats_\(timestamp)", ext: "png")
            try ImageAnnotationRenderer.writeCGImage(image, format: .png, quality: 1.0, to: targetURL)
            let displayDir = (dir.path as NSString).abbreviatingWithTildeInPath
            FinderHUD.showSuccess("已保存到 \(displayDir)/\(targetURL.lastPathComponent)")
        } catch {
            FinderHUD.showFailure("静默保存失败：\(error.localizedDescription)")
        }
    }

    private func uniqueFileURL(in dir: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent("\(baseName).\(ext)")
        var index = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName)_\(index).\(ext)")
            index += 1
        }
        return candidate
    }

    private static let filenameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()

    // MARK: - 剪贴板图片解析

    private func extractCGImage(from pb: NSPasteboard) -> CGImage? {
        // 1. 优先判断是否为访达复制的文件 URL：访达复制文件时会附带文件图标 TIFF，若先读 TIFF 会误钉图标而非原图
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            if let first = urls.first,
               ImageFormats.isSupported(first),
               !ImageFormats.isSVG(first),
               let data = try? Data(contentsOf: first),
               let cg = decodeCGImage(from: data) {
                return cg
            }
            // 若剪贴板里是文件 URL 但不是图片（例如文件夹或 .txt），仅在显式存在 PNG 位图时才回落，避免把访达图标钉出来
            if let png = pb.data(forType: .png), let img = decodeCGImage(from: png) {
                return img
            }
            return nil
        }

        // 2. 纯位图数据（截图、网页复制图片、设计软件复制图层等）
        if let png = pb.data(forType: .png), let img = decodeCGImage(from: png) {
            return img
        }
        if let tiff = pb.data(forType: .tiff), let img = decodeCGImage(from: tiff) {
            return img
        }
        if let nsImage = NSImage(pasteboard: pb) {
            var rect = CGRect(origin: .zero, size: nsImage.size)
            if let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                return cg
            }
        }
        return nil
    }

    /// 解码图片并按 EXIF Orientation 校正朝向（防止竖拍 JPEG/HEIC 钉图横躺或倒置）
    private func decodeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        guard orientation != 1 else { return rawImage }

        let oriented = CIImage(cgImage: rawImage).oriented(forExifOrientation: Int32(orientation))
        return Self.orientationCIContext.createCGImage(oriented, from: oriented.extent) ?? rawImage
    }

    // MARK: - 录屏权限引导

    private func presentPermissionAlert() {
        guard !isShowingPermissionAlert else { return }
        isShowingPermissionAlert = true
        defer { isShowingPermissionAlert = false }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "需要「录屏与系统录音」权限"
        alert.informativeText = "ClipStats 需要录屏权限才能截取屏幕区域。请在系统设置中勾选 ClipStats，授权后若仍未生效请重新打开 ClipStats。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenCaptureEngine.openScreenRecordingSettings()
        }
    }
}

// MARK: - 保存对话框格式同步

private final class ScreenshotSaveFormatTarget: NSObject {
    weak var panel: NSSavePanel?
    let formats: [ImageExportFormat]

    init(panel: NSSavePanel, formats: [ImageExportFormat]) {
        self.panel = panel
        self.formats = formats
    }

    @objc func formatChanged(_ sender: NSPopUpButton) {
        guard let panel else { return }
        let idx = max(0, min(sender.indexOfSelectedItem, formats.count - 1))
        let format = formats[idx]
        panel.allowedContentTypes = [format.utType]
        let stem = (panel.nameFieldStringValue as NSString).deletingPathExtension
        let safeStem = stem.isEmpty ? "ClipStats_Screenshot" : stem
        panel.nameFieldStringValue = "\(safeStem).\(format.fileExtension)"
    }
}
