import SwiftUI
import AppKit

// MARK: - 视图模型

final class ImageViewerModel: ObservableObject {
    @Published var currentURL: URL
    @Published var metadata: ImageMetadata?
    @Published var neighbors: [URL] = []
    @Published var currentIndex: Int = 0
    @Published var currentPage: Int = 0
    @Published var zoomPercent: Int = 100
    @Published var isLoadingPreview: Bool = true
    @Published var isLoadingFullRes: Bool = false
    @Published var isFullResLoaded: Bool = false
    @Published var useFullRAW: Bool = false
    @Published var errorMessage: String?

    // 动图状态
    @Published var isAnimating: Bool = false
    @Published var animFrameIndex: Int = 0
    @Published var animFrameCount: Int = 1

    // 旋转与标注状态
    @Published var rotationQuarterTurns: Int = 0
    @Published var showAnnotationBar: Bool = false
    @Published var activeTool: ImageAnnotationTool = .none
    @Published var activeColorHex: UInt32 = ImageAnnotationColor.presets[0].hex
    @Published var strokeScaleIndex: Int = 1 // 0: 细(0.65), 1: 中(1.0), 2: 粗(1.6)
    @Published var annotations: [ImageAnnotation] = []
    @Published var selectedAnnotationID: UUID?
    @Published var nextStepNumber: Int = 1
    @Published var isExporting: Bool = false

    var selectedStepNumber: Int? {
        guard let sel = selectedAnnotationID,
              let item = annotations.first(where: { $0.id == sel }),
              case .step(_, _, let num, _) = item.kind else { return nil }
        return num
    }

    private var undoStack: [[ImageAnnotation]] = []
    private var redoStack: [[ImageAnnotation]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasUnsavedChanges: Bool { !annotations.isEmpty || (rotationQuarterTurns % 4 != 0) }
    var canOverwriteOriginal: Bool {
        guard let meta = metadata, !meta.isSVG, !meta.isRAW, !meta.isAnimated, !meta.isMultiPage else {
            return false
        }
        return ImageExportFormat.exactMatch(for: currentURL) != nil
    }
    var strokeScale: CGFloat {
        switch strokeScaleIndex {
        case 0: return 0.65
        case 2: return 1.6
        default: return 1.0
        }
    }

    // 回调（由 WindowController 绑定）
    var onNavigate: ((Int) -> Void)?
    var onPageChange: ((Int) -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onStepFrame: ((Int) -> Void)?
    var onToggleFullRAW: (() -> Void)?
    var onZoomIn: (() -> Void)?
    var onZoomOut: (() -> Void)?
    var onZoomFit: (() -> Void)?
    var onZoomActual: (() -> Void)?
    var onRotate: (() -> Void)?
    var onToolChange: ((ImageAnnotationTool) -> Void)?
    var onColorChange: ((UInt32) -> Void)?
    var onStrokeScaleChange: ((CGFloat) -> Void)?
    var onStepNumberAdjusted: ((Int) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onDeleteSelected: (() -> Void)?
    var onClearAnnotations: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSaveCopy: (() -> Void)?
    var onOverwriteOriginal: (() -> Void)?
    var onRevealInFinder: (() -> Void)?

    init(url: URL) {
        self.currentURL = url
    }

    func resetEditingState() {
        rotationQuarterTurns = 0
        annotations = []
        selectedAnnotationID = nil
        nextStepNumber = 1
        undoStack.removeAll()
        redoStack.removeAll()
        activeTool = .none
    }

    func commitAnnotations(_ next: [ImageAnnotation]) {
        undoStack.append(annotations)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        annotations = next
        if let sel = selectedAnnotationID, !next.contains(where: { $0.id == sel }) {
            selectedAnnotationID = nil
        }
    }

    func performUndo() -> [ImageAnnotation]? {
        guard let prev = undoStack.popLast() else { return nil }
        redoStack.append(annotations)
        annotations = prev
        selectedAnnotationID = nil
        return prev
    }

    func performRedo() -> [ImageAnnotation]? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(annotations)
        annotations = next
        selectedAnnotationID = nil
        return next
    }
}

// MARK: - AppKit 画布桥接

private struct ImageCanvasRepresentable: NSViewRepresentable {
    let canvas: ImageCanvasView

    func makeNSView(context: Context) -> ImageCanvasView {
        canvas
    }

    func updateNSView(_ nsView: ImageCanvasView, context: Context) {}
}

// MARK: - 沉浸式 Liquid Glass 看图视图

struct ImageViewerRootView: View {
    @ObservedObject var model: ImageViewerModel
    let canvas: ImageCanvasView
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            canvasBackground
                .ignoresSafeArea()

            ImageCanvasRepresentable(canvas: canvas)
                .ignoresSafeArea()

            if let error = model.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(22)
                .liquidGlassPanel(cornerRadius: 16)
            } else if model.isLoadingPreview {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在打开图片…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .liquidGlassPanel(cornerRadius: 14)
            }

            if model.isExporting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在高清导出…")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .liquidGlassPanel(cornerRadius: 14)
            }

            VStack(spacing: 0) {
                topBar
                    .padding(.top, 10)
                    .padding(.horizontal, 78) // 避开左上角红绿灯窗口按钮

                Spacer(minLength: 0)

                if model.showAnnotationBar && !(model.metadata?.isSVG ?? false) {
                    annotationBar
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomBar
                    .padding(.bottom, 14)
                    .padding(.horizontal, 16)
            }
        }
        .preferredColorScheme(store.settings.interfaceAppearance.colorScheme)
        .animation(.easeOut(duration: 0.16), value: model.showAnnotationBar)
    }

    private var canvasBackground: Color {
        colorScheme == .dark ? Color(hex: 0x141416) : Color(hex: 0xECEEF2)
    }

    // MARK: - 顶部信息与翻页栏

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Text(model.currentURL.lastPathComponent + (model.hasUnsavedChanges ? " •" : ""))
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let meta = model.metadata {
                    infoBadge(meta.formatName, tint: .accentColor)
                    infoBadge(meta.resolutionText)
                    if meta.fileSize > 0 {
                        infoBadge(Fmt.bytes(Double(meta.fileSize)))
                    }
                    if meta.bitsPerComponent > 8 {
                        infoBadge("\(meta.bitsPerComponent)-bit", tint: .purple)
                    }
                    if meta.needsTiledRendering {
                        infoBadge("大图瓦片", tint: .green)
                    }
                }

                if model.isLoadingFullRes {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("解码原图")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if model.metadata?.isRAW == true {
                Divider().frame(height: 14)
                Button {
                    model.onToggleFullRAW?()
                } label: {
                    Text(model.useFullRAW ? "完整 RAW" : "快速预览")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(model.useFullRAW ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("在 RAW 内嵌预览与完整 RAW 解码之间切换")
            }

            if let meta = model.metadata, meta.isMultiPage {
                Divider().frame(height: 14)
                HStack(spacing: 4) {
                    miniIconButton("chevron.left", help: "上一页") {
                        model.onPageChange?(-1)
                    }
                    Text("页 \(model.currentPage + 1)/\(meta.frameCount)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    miniIconButton("chevron.right", help: "下一页") {
                        model.onPageChange?(1)
                    }
                }
            }

            if let meta = model.metadata, meta.isAnimated {
                Divider().frame(height: 14)
                HStack(spacing: 4) {
                    miniIconButton(model.isAnimating ? "pause.fill" : "play.fill", help: "播放/暂停（空格）") {
                        model.onTogglePlayPause?()
                    }
                    miniIconButton("backward.frame", help: "上一帧") {
                        model.onStepFrame?(-1)
                    }
                    Text("\(model.animFrameIndex + 1)/\(model.animFrameCount)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    miniIconButton("forward.frame", help: "下一帧") {
                        model.onStepFrame?(1)
                    }
                }
            }

            if model.neighbors.count > 1 {
                Divider().frame(height: 14)
                HStack(spacing: 4) {
                    miniIconButton("chevron.left", help: "上一张（←）") {
                        model.onNavigate?(-1)
                    }
                    Text("\(model.currentIndex + 1) / \(model.neighbors.count)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    miniIconButton("chevron.right", help: "下一张（→）") {
                        model.onNavigate?(1)
                    }
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .liquidGlassPanel(cornerRadius: 14)
    }

    // MARK: - 标注子工具栏

    private var annotationBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(ImageAnnotationTool.allCases) { tool in
                    Button {
                        model.activeTool = tool
                        model.onToolChange?(tool)
                    } label: {
                        Image(systemName: tool.symbolName)
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 26, height: 24)
                            .foregroundStyle(model.activeTool == tool ? Color.white : Color.primary)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(model.activeTool == tool ? Color.accentColor : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                }
            }

            Divider().frame(height: 16)

            HStack(spacing: 5) {
                ForEach(ImageAnnotationColor.presets) { preset in
                    Button {
                        model.activeColorHex = preset.hex
                        model.onColorChange?(preset.hex)
                    } label: {
                        Circle()
                            .fill(Color(hex: preset.hex))
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        model.activeColorHex == preset.hex ? Color.accentColor : Color.primary.opacity(0.25),
                                        lineWidth: model.activeColorHex == preset.hex ? 2.2 : 0.8
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }

            Divider().frame(height: 16)

            HStack(spacing: 4) {
                ForEach([(0, "细"), (1, "中"), (2, "粗")], id: \.0) { idx, label in
                    Button {
                        model.strokeScaleIndex = idx
                        model.onStrokeScaleChange?(model.strokeScale)
                    } label: {
                        Text(label)
                            .font(.system(size: 10.5, weight: model.strokeScaleIndex == idx ? .semibold : .regular))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(model.strokeScaleIndex == idx ? Color.accentColor.opacity(0.2) : Color.clear)
                            )
                            .foregroundStyle(model.strokeScaleIndex == idx ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if model.activeTool == .step || model.selectedStepNumber != nil {
                Divider().frame(height: 16)
                let currentVal = model.selectedStepNumber ?? model.nextStepNumber
                HStack(spacing: 4) {
                    Text(model.selectedStepNumber != nil ? "当前序号" : "下一序号")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Button {
                        model.onStepNumberAdjusted?(max(0, currentVal - 1))
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 17, height: 17)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(currentVal <= 0)

                    Text("\(currentVal)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(minWidth: 20)

                    Button {
                        model.onStepNumberAdjusted?(min(999, currentVal + 1))
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 17, height: 17)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(currentVal >= 999)
                }
            }

            Divider().frame(height: 16)

            HStack(spacing: 4) {
                miniIconButton("arrow.uturn.backward", help: "撤销（⌘Z）") {
                    model.onUndo?()
                }
                .disabled(!model.canUndo)
                .opacity(model.canUndo ? 1 : 0.35)

                miniIconButton("arrow.uturn.forward", help: "重做（⌘⇧Z）") {
                    model.onRedo?()
                }
                .disabled(!model.canRedo)
                .opacity(model.canRedo ? 1 : 0.35)

                if model.selectedAnnotationID != nil {
                    miniIconButton("trash", help: "删除选中标注（⌫）") {
                        model.onDeleteSelected?()
                    }
                }

                if !model.annotations.isEmpty {
                    Button("清空") {
                        model.onClearAnnotations?()
                    }
                    .font(.system(size: 10.5))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 4)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .liquidGlassPanel(cornerRadius: 14)
    }

    // MARK: - 底部缩放与操作栏

    private var bottomBar: some View {
        HStack(spacing: 8) {
            // 缩放组
            HStack(spacing: 4) {
                miniIconButton("minus.magnifyingglass", help: "缩小（⌘-）") {
                    model.onZoomOut?()
                }
                Button {
                    if model.zoomPercent == 100 {
                        model.onZoomFit?()
                    } else {
                        model.onZoomActual?()
                    }
                } label: {
                    Text("\(model.zoomPercent)%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .frame(minWidth: 44)
                }
                .buttonStyle(.plain)
                .help("在 100% 原始像素与适应窗口间切换（⌘1 / ⌘0）")

                miniIconButton("plus.magnifyingglass", help: "放大（⌘+）") {
                    model.onZoomIn?()
                }
                miniIconButton("arrow.up.left.and.arrow.down.right", help: "适应窗口（⌘0）") {
                    model.onZoomFit?()
                }
            }

            if !(model.metadata?.isSVG ?? false) {
                Divider().frame(height: 16)

                miniIconButton("rotate.right", help: "顺时针旋转 90°（⌘R）") {
                    model.onRotate?()
                }

                Button {
                    model.showAnnotationBar.toggle()
                    if !model.showAnnotationBar {
                        model.activeTool = .none
                        model.onToolChange?(.none)
                    } else if model.activeTool == .none {
                        model.activeTool = .arrow
                        model.onToolChange?(.arrow)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil.and.outline")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("标注")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(model.showAnnotationBar ? Color.accentColor : Color.primary.opacity(0.06))
                    )
                    .foregroundStyle(model.showAnnotationBar ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .help("展开/收起标注工具栏")
            }

            Divider().frame(height: 16)

            // 导出与文件组
            HStack(spacing: 6) {
                miniIconButton("doc.on.doc", help: "复制图片（⌘C）") {
                    model.onCopy?()
                }

                if !(model.metadata?.isSVG ?? false) {
                    Button {
                        model.onSaveCopy?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 11))
                            Text("另存副本")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(model.hasUnsavedChanges ? Color.accentColor : Color.primary.opacity(0.06))
                        )
                        .foregroundStyle(model.hasUnsavedChanges ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .help("默认另存为副本（⌘S）")

                    if model.hasUnsavedChanges && model.canOverwriteOriginal {
                        Button("覆盖原图") {
                            model.onOverwriteOriginal?()
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.12))
                        )
                        .buttonStyle(.plain)
                        .help("直接覆写原始图片文件")
                    }
                }

                miniIconButton("folder", help: "在访达中显示") {
                    model.onRevealInFinder?()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .liquidGlassPanel(cornerRadius: 14)
    }

    private func infoBadge(_ text: String, tint: Color = .secondary) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.12))
            .clipShape(Capsule())
            .foregroundStyle(tint)
    }

    private func miniIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - 独立看图窗口（拦截快捷键）

private final class ImageViewerNSWindow: NSWindow {
    var onKeyEvent: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKeyEvent?(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEvent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 窗口控制器

final class ImageViewerWindowController: NSObject, NSWindowDelegate {

    let id = UUID()
    private(set) var currentURL: URL
    private let model: ImageViewerModel
    private let canvas = ImageCanvasView()
    private var window: ImageViewerNSWindow?
    private var animationPlayer: ImageAnimationPlayer?
    private var loadGeneration: Int = 0

    var onClose: ((ImageViewerWindowController) -> Void)?

    init(url: URL) {
        self.currentURL = url
        self.model = ImageViewerModel(url: url)
        super.init()
        bindCallbacks()
    }

    func show(cascadeFrom previousFrame: NSRect? = nil) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let initialSize = defaultWindowSize()
        let hosting = NSHostingController(rootView: ImageViewerRootView(model: model, canvas: canvas))
        let win = ImageViewerNSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = currentURL.lastPathComponent
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 560, height: 400)
        win.isReleasedWhenClosed = false
        win.appearance = SettingsStore.shared.settings.interfaceAppearance.nsAppearance
        win.contentViewController = hosting
        win.delegate = self
        win.onKeyEvent = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }

        let mouse = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        if let prev = previousFrame, let screen = activeScreen?.visibleFrame {
            var origin = NSPoint(x: prev.origin.x + 26, y: prev.origin.y - 26)
            if origin.x + initialSize.width > screen.maxX - 16 || origin.y < screen.minY + 16 {
                origin = NSPoint(x: screen.midX - initialSize.width / 2, y: screen.midY - initialSize.height / 2)
            }
            win.setFrameOrigin(origin)
        } else if let screen = activeScreen?.visibleFrame {
            let origin = NSPoint(
                x: (screen.midX - initialSize.width / 2).rounded(),
                y: (screen.midY - initialSize.height / 2).rounded()
            )
            win.setFrameOrigin(origin)
        } else {
            win.center()
        }

        self.window = win
        win.makeKeyAndOrderFront(nil)
        open(url: currentURL, scanNeighbors: true)
    }

    var frame: NSRect? { window?.frame }

    func applyAppearance(_ mode: InterfaceAppearance) {
        window?.appearance = mode.nsAppearance
    }

    func open(url: URL, scanNeighbors: Bool = true) {
        let previousURL = currentURL
        currentURL = url
        model.currentURL = url
        model.currentPage = 0
        model.useFullRAW = false
        model.errorMessage = nil
        model.resetEditingState()
        canvas.setAnnotationTool(.none)
        canvas.setAnnotations([])
        canvas.setSelectedAnnotation(nil)
        canvas.setNextStepNumber(1)
        window?.title = url.lastPathComponent

        animationPlayer?.stop()
        animationPlayer = nil
        model.isAnimating = false

        if previousURL.standardizedFileURL.path != url.standardizedFileURL.path {
            ImageLoader.shared.evictFullImage(for: previousURL)
        }

        loadCurrentPage()

        if scanNeighbors {
            let previewCap = ImageLoader.preferredPreviewPixelSize(for: window)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let list = ImageFormats.neighborImages(around: url)
                let targetPath = url.standardizedFileURL.path
                let idx = list.firstIndex { $0.standardizedFileURL.path == targetPath } ?? 0
                DispatchQueue.main.async {
                    guard let self, self.currentURL.standardizedFileURL.path == targetPath else { return }
                    self.model.neighbors = list
                    self.model.currentIndex = idx
                    ImageLoader.shared.prefetchNeighbors(around: idx, in: list, maxPixelSize: previewCap)
                }
            }
        } else if let idx = model.neighbors.firstIndex(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) {
            model.currentIndex = idx
            let previewCap = ImageLoader.preferredPreviewPixelSize(for: window)
            ImageLoader.shared.prefetchNeighbors(around: idx, in: model.neighbors, maxPixelSize: previewCap)
        }
    }

    func canCloseSafely() -> Bool {
        confirmDiscardChangesIfNeeded()
    }

    func closeWindow() {
        animationPlayer?.stop()
        animationPlayer = nil
        ImageLoader.shared.evictFullImage(for: currentURL)
        let win = window
        window = nil
        win?.orderOut(nil)
        win?.contentViewController = nil
        onClose?(self)
    }

    // MARK: - 加载当前图片/页

    private func loadCurrentPage() {
        loadGeneration += 1
        let gen = loadGeneration
        let url = currentURL
        let page = model.currentPage
        let fullRAW = model.useFullRAW

        model.isLoadingPreview = true
        model.isLoadingFullRes = false
        model.isFullResLoaded = false
        model.errorMessage = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let meta = ImageLoader.shared.probe(url: url, pageIndex: page)
            DispatchQueue.main.async {
                guard let self, self.loadGeneration == gen else { return }
                guard let meta else {
                    self.model.isLoadingPreview = false
                    self.model.errorMessage = "无法识别或打开图片「\(url.lastPathComponent)」"
                    return
                }
                self.model.metadata = meta

                if meta.isSVG {
                    self.model.isLoadingPreview = false
                    self.canvas.displaySVG(url: url)
                    return
                }

                if meta.isAnimated {
                    self.startAnimatedPlayback(url: url, meta: meta, generation: gen)
                    return
                }

                let previewCap = ImageLoader.preferredPreviewPixelSize(for: self.window)

                ImageLoader.shared.loadPreview(url: url, pageIndex: page, maxPixelSize: previewCap) { [weak self] preview in
                    guard let self, self.loadGeneration == gen else { return }
                    self.model.isLoadingPreview = false
                    guard let preview else {
                        self.model.errorMessage = "图片解码失败，文件可能已损坏。"
                        return
                    }
                    let size = meta.pixelWidth > 0 && meta.pixelHeight > 0
                        ? meta.pixelSize
                        : CGSize(width: preview.width, height: preview.height)
                    self.canvas.displayRaster(
                        pixelSize: size,
                        needsTiled: meta.needsTiledRendering,
                        preview: preview,
                        quarterTurns: self.model.rotationQuarterTurns
                    )
                    if fullRAW && meta.isRAW {
                        self.loadFullResolution(url: url, page: page, useFullRAW: true, generation: gen)
                    }
                }
            }
        }
    }

    private func loadFullResolution(url: URL, page: Int, useFullRAW: Bool, generation: Int) {
        guard !model.isLoadingFullRes else { return }
        model.isLoadingFullRes = true
        ImageLoader.shared.loadFullImage(url: url, pageIndex: page, useFullRAW: useFullRAW) { [weak self] full in
            guard let self, self.loadGeneration == generation else { return }
            self.model.isLoadingFullRes = false
            if let full {
                self.model.isFullResLoaded = true
                self.canvas.applyFullResolution(full)
            }
        }
    }

    private func startAnimatedPlayback(url: URL, meta: ImageMetadata, generation: Int) {
        animationPlayer?.stop()
        animationPlayer = nil
        ImageAnimationPlayer.createAsync(url: url) { [weak self] player in
            guard let self, self.loadGeneration == generation else { return }
            guard let player else {
                self.model.isLoadingPreview = false
                self.model.errorMessage = "无法播放动图。"
                return
            }
            self.animationPlayer = player
            self.model.animFrameCount = meta.frameCount
            self.model.animFrameIndex = 0
            self.model.isAnimating = true
            var configured = false

            player.onFrame = { [weak self] frame, index, total in
                guard let self, self.loadGeneration == generation else { return }
                self.model.animFrameIndex = index
                self.model.animFrameCount = total
                if !configured {
                    configured = true
                    self.model.isLoadingPreview = false
                    let size = meta.pixelWidth > 0 ? meta.pixelSize : CGSize(width: frame.width, height: frame.height)
                    self.canvas.displayRaster(
                        pixelSize: size,
                        needsTiled: false,
                        preview: frame,
                        quarterTurns: self.model.rotationQuarterTurns
                    )
                } else {
                    self.canvas.updateAnimatedFrame(frame)
                }
            }
            player.start()
        }
    }

    // MARK: - 回调绑定

    private func bindCallbacks() {
        canvas.onZoomChange = { [weak self] percent in
            self?.model.zoomPercent = max(1, Int((percent * 100).rounded()))
        }
        canvas.onNeedFullResolution = { [weak self] in
            guard let self, let meta = self.model.metadata, !meta.isSVG, !meta.isAnimated else { return }
            // RAW 默认保持快速预览，只有用户主动切换或明显放大时再解完整 RAW
            if meta.isRAW && !self.model.useFullRAW { return }
            self.loadFullResolution(
                url: self.currentURL,
                page: self.model.currentPage,
                useFullRAW: self.model.useFullRAW,
                generation: self.loadGeneration
            )
        }
        canvas.onAnnotationsChange = { [weak self] items in
            self?.model.commitAnnotations(items)
        }
        canvas.onSelectionChange = { [weak self] id in
            guard let self else { return }
            self.model.selectedAnnotationID = id
            if let id, let item = self.model.annotations.first(where: { $0.id == id }) {
                self.model.activeColorHex = item.colorHex
                self.canvas.setAnnotationColor(item.colorHex)
            }
        }
        canvas.onNextStepNumberChange = { [weak self] num in
            self?.model.nextStepNumber = num
        }

        model.onNavigate = { [weak self] delta in self?.navigate(delta: delta) }
        model.onPageChange = { [weak self] delta in self?.changePage(delta: delta) }
        model.onTogglePlayPause = { [weak self] in
            guard let self, let player = self.animationPlayer else { return }
            player.togglePlayPause()
            self.model.isAnimating = player.isPlaying
        }
        model.onStepFrame = { [weak self] delta in
            guard let self, let player = self.animationPlayer else { return }
            player.step(delta: delta)
            self.model.isAnimating = false
        }
        model.onToggleFullRAW = { [weak self] in
            guard let self else { return }
            self.model.useFullRAW.toggle()
            if self.model.useFullRAW {
                self.loadFullResolution(
                    url: self.currentURL,
                    page: self.model.currentPage,
                    useFullRAW: true,
                    generation: self.loadGeneration
                )
            } else {
                self.loadCurrentPage()
            }
        }
        model.onZoomIn = { [weak self] in self?.canvas.zoomIn() }
        model.onZoomOut = { [weak self] in self?.canvas.zoomOut() }
        model.onZoomFit = { [weak self] in self?.canvas.zoomToFit() }
        model.onZoomActual = { [weak self] in self?.canvas.zoomToActualSize() }
        model.onRotate = { [weak self] in
            guard let self else { return }
            self.canvas.commitActiveTextIfNeeded()
            self.model.rotationQuarterTurns = (self.model.rotationQuarterTurns + 1) % 4
            self.canvas.setRotation(quarterTurns: self.model.rotationQuarterTurns)
        }
        model.onToolChange = { [weak self] tool in
            self?.canvas.setAnnotationTool(tool)
        }
        model.onColorChange = { [weak self] hex in
            guard let self else { return }
            self.canvas.setAnnotationColor(hex)
            if let sel = self.model.selectedAnnotationID,
               let idx = self.model.annotations.firstIndex(where: { $0.id == sel }),
               self.model.annotations[idx].supportsColor,
               self.model.annotations[idx].colorHex != hex {
                var next = self.model.annotations
                next[idx].colorHex = hex
                self.model.commitAnnotations(next)
                self.canvas.setAnnotations(next)
            }
        }
        model.onStrokeScaleChange = { [weak self] scale in
            guard let self else { return }
            self.canvas.setStrokeScale(scale)
            if let sel = self.model.selectedAnnotationID,
               let idx = self.model.annotations.firstIndex(where: { $0.id == sel }),
               let meta = self.model.metadata {
                let sz = meta.pixelSize
                var next = self.model.annotations
                next[idx].applyStrokeScale(
                    lineWidth: ImageAnnotationRenderer.defaultLineWidth(for: sz, scaleMultiplier: scale),
                    fontSize: ImageAnnotationRenderer.defaultFontSize(for: sz, scaleMultiplier: scale),
                    stepRadius: ImageAnnotationRenderer.defaultStepRadius(for: sz, scaleMultiplier: scale),
                    mosaicBlock: max(8, max(sz.width, sz.height) / 140.0 * scale),
                    blurRadius: max(10, max(sz.width, sz.height) / 120.0 * scale)
                )
                guard next[idx] != self.model.annotations[idx] else { return }
                self.model.commitAnnotations(next)
                self.canvas.setAnnotations(next)
            }
        }
        model.onStepNumberAdjusted = { [weak self] newVal in
            guard let self else { return }
            self.canvas.cancelActiveTextIfNeeded()
            let clamped = max(0, min(999, newVal))
            if let sel = self.model.selectedAnnotationID,
               let idx = self.model.annotations.firstIndex(where: { $0.id == sel }),
               case .step(_, _, let oldNum, _) = self.model.annotations[idx].kind {
                guard oldNum != clamped else { return }
                var next = self.model.annotations
                next[idx].updateStepNumber(clamped)
                self.model.commitAnnotations(next)
                self.canvas.setAnnotations(next)
                self.model.nextStepNumber = min(999, clamped + 1)
                self.canvas.setNextStepNumber(self.model.nextStepNumber)
            } else {
                self.model.nextStepNumber = clamped
                self.canvas.setNextStepNumber(clamped)
            }
        }
        model.onUndo = { [weak self] in
            guard let self else { return }
            self.canvas.cancelActiveTextIfNeeded()
            guard let prev = self.model.performUndo() else { return }
            self.canvas.setAnnotations(prev)
            self.canvas.setSelectedAnnotation(nil)
            let nextStep = ImageAnnotation.nextStepNumber(in: prev)
            self.model.nextStepNumber = nextStep
            self.canvas.setNextStepNumber(nextStep)
        }
        model.onRedo = { [weak self] in
            guard let self else { return }
            self.canvas.cancelActiveTextIfNeeded()
            guard let next = self.model.performRedo() else { return }
            self.canvas.setAnnotations(next)
            self.canvas.setSelectedAnnotation(nil)
            let nextStep = ImageAnnotation.nextStepNumber(in: next)
            self.model.nextStepNumber = nextStep
            self.canvas.setNextStepNumber(nextStep)
        }
        model.onDeleteSelected = { [weak self] in self?.deleteSelectedAnnotation() }
        model.onClearAnnotations = { [weak self] in
            guard let self, !self.model.annotations.isEmpty else { return }
            self.canvas.cancelActiveTextIfNeeded()
            self.model.commitAnnotations([])
            self.canvas.setAnnotations([])
            self.canvas.setSelectedAnnotation(nil)
            self.model.nextStepNumber = 1
            self.canvas.setNextStepNumber(1)
        }
        model.onCopy = { [weak self] in self?.copyImage() }
        model.onSaveCopy = { [weak self] in self?.saveAsCopy() }
        model.onOverwriteOriginal = { [weak self] in self?.overwriteOriginal() }
        model.onRevealInFinder = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([self.currentURL])
        }
    }

    // MARK: - 导航与编辑操作

    private func navigate(delta: Int) {
        guard model.neighbors.count > 1 else { return }
        guard confirmDiscardChangesIfNeeded() else { return }
        let count = model.neighbors.count
        let nextIndex = (model.currentIndex + delta % count + count) % count
        open(url: model.neighbors[nextIndex], scanNeighbors: false)
    }

    private func changePage(delta: Int) {
        guard let meta = model.metadata, meta.isMultiPage else { return }
        guard confirmDiscardChangesIfNeeded() else { return }
        let count = meta.frameCount
        model.currentPage = (model.currentPage + delta % count + count) % count
        model.resetEditingState()
        canvas.setAnnotationTool(.none)
        canvas.setAnnotations([])
        canvas.setSelectedAnnotation(nil)
        canvas.setNextStepNumber(1)
        loadCurrentPage()
    }

    private func deleteSelectedAnnotation() {
        canvas.cancelActiveTextIfNeeded()
        guard let sel = model.selectedAnnotationID else { return }
        let next = model.annotations.filter { $0.id != sel }
        model.commitAnnotations(next)
        canvas.setAnnotations(next)
        canvas.setSelectedAnnotation(nil)
        let nextStep = ImageAnnotation.nextStepNumber(in: next)
        model.nextStepNumber = nextStep
        canvas.setNextStepNumber(nextStep)
    }

    private var activeExportPageIndex: Int {
        model.metadata?.isAnimated == true ? model.animFrameIndex : model.currentPage
    }

    func copyImage() {
        canvas.commitActiveTextIfNeeded()
        guard let meta = model.metadata, !meta.isSVG else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([currentURL as NSURL])
            FinderHUD.showSuccess("已复制图片文件")
            return
        }
        let url = currentURL
        let page = activeExportPageIndex
        let fullRAW = model.useFullRAW
        let anns = model.annotations
        let rot = model.rotationQuarterTurns

        DispatchQueue.global(qos: .userInitiated).async {
            guard let pngData = ImageAnnotationRenderer.renderPasteboardPNGData(
                sourceURL: url,
                pageIndex: page,
                useFullRAW: fullRAW,
                annotations: anns,
                rotationQuarterTurns: rot
            ) else { return }
            DispatchQueue.main.async {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setData(pngData, forType: .png)
                FinderHUD.showSuccess("已复制图片到剪贴板")
            }
        }
    }

    /// 默认保存行为：另存为副本（不覆盖珍贵的 40MB+ 原图）
    func saveAsCopy() {
        canvas.commitActiveTextIfNeeded()
        guard !model.isExporting, let meta = model.metadata, !meta.isSVG else { return }

        let panel = NSSavePanel()
        let inferred = ImageExportFormat.inferred(from: currentURL)
        let stem = currentURL.deletingPathExtension().lastPathComponent
        let suffix = model.hasUnsavedChanges ? "（已标注）" : " 副本"
        panel.directoryURL = currentURL.deletingLastPathComponent()
        panel.allowedContentTypes = [inferred.utType]
        panel.nameFieldStringValue = "\(stem)\(suffix).\(inferred.fileExtension)"
        panel.canCreateDirectories = true
        panel.prompt = "保存副本"

        let formatPopup = NSPopUpButton(frame: NSRect(x: 52, y: 8, width: 140, height: 24), pullsDown: false)
        for fmt in ImageExportFormat.allCases { formatPopup.addItem(withTitle: fmt.title) }
        if let idx = ImageExportFormat.allCases.firstIndex(of: inferred) {
            formatPopup.selectItem(at: idx)
        }

        // 切换格式时实时同步 NSSavePanel 的扩展名与 allowedContentTypes，确保系统覆盖确认校验的就是最终目标文件
        let formatSync = SaveFormatSyncTarget(panel: panel, popup: formatPopup)
        formatPopup.target = formatSync
        formatPopup.action = #selector(SaveFormatSyncTarget.formatChanged)

        let sizePopup = NSPopUpButton(frame: NSRect(x: 254, y: 8, width: 120, height: 24), pullsDown: false)
        sizePopup.addItems(withTitles: ["原始分辨率", "最大 8K", "最大 4K"])
        sizePopup.selectItem(at: 0)

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: 40))
        let fmtLabel = NSTextField(labelWithString: "格式：")
        fmtLabel.frame = NSRect(x: 8, y: 11, width: 44, height: 18)
        let sizeLabel = NSTextField(labelWithString: "尺寸：")
        sizeLabel.frame = NSRect(x: 206, y: 11, width: 44, height: 18)
        accessory.addSubview(fmtLabel)
        accessory.addSubview(formatPopup)
        accessory.addSubview(sizeLabel)
        accessory.addSubview(sizePopup)
        panel.accessoryView = accessory

        let response = withExtendedLifetime(formatSync) { panel.runModal() }
        guard response == .OK, let targetURL = panel.url else { return }

        let chosenFormat = ImageExportFormat.allCases[max(0, formatPopup.indexOfSelectedItem)]
        let maxDim: Int?
        switch sizePopup.indexOfSelectedItem {
        case 1: maxDim = 8192
        case 2: maxDim = 4096
        default: maxDim = nil
        }

        performExport(format: chosenFormat, maxDimension: maxDim, to: targetURL, isOverwrite: false)
    }

    /// 可选操作：仅对单帧静态 PNG/JPEG/HEIC/TIFF 允许确认后直接覆盖原图；动图/多页/RAW/PSD/WebP 等一律引导另存副本防损毁。
    func overwriteOriginal() {
        canvas.commitActiveTextIfNeeded()
        guard !model.isExporting, let meta = model.metadata, !meta.isSVG else { return }
        guard let exactFormat = ImageExportFormat.exactMatch(for: currentURL),
              !meta.isRAW, !meta.isAnimated, !meta.isMultiPage else {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "该格式不支持直接覆盖原图"
            alert.informativeText = "为避免破坏动图帧、多页文档、相机 RAW 或专有格式元数据，请使用「另存副本」导出为 PNG / JPEG / HEIC / TIFF。"
            alert.addButton(withTitle: "另存副本…")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                saveAsCopy()
            }
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认直接覆盖原图？"
        alert.informativeText = "将会把当前标注与旋转直接写入「\(currentURL.lastPathComponent)」，原图内容无法撤销恢复。"
        alert.addButton(withTitle: "覆盖原图")
        alert.addButton(withTitle: "改为另存副本…")
        alert.addButton(withTitle: "取消")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            performExport(format: exactFormat, maxDimension: nil, to: currentURL, isOverwrite: true)
        case .alertSecondButtonReturn:
            saveAsCopy()
        default:
            break
        }
    }

    private func performExport(format: ImageExportFormat,
                               maxDimension: Int?,
                               to destination: URL,
                               isOverwrite: Bool) {
        guard !model.isExporting else { return }
        let source = currentURL
        let page = activeExportPageIndex
        let fullRAW = model.useFullRAW
        let anns = model.annotations
        let rot = model.rotationQuarterTurns

        model.isExporting = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tempOut = isOverwrite
                ? destination.deletingLastPathComponent()
                    .appendingPathComponent(".clipstats-img-\(UUID().uuidString).\(format.fileExtension)")
                : destination

            do {
                try ImageAnnotationRenderer.export(
                    sourceURL: source,
                    pageIndex: page,
                    useFullRAW: fullRAW,
                    annotations: anns,
                    rotationQuarterTurns: rot,
                    format: format,
                    quality: 0.92,
                    maxDimension: maxDimension,
                    to: tempOut
                )
                if isOverwrite {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempOut)
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.model.isExporting = false
                    if isOverwrite {
                        // 同时清理预览图与全分辨率两级缓存，避免重新加载读到旧图
                        ImageLoader.shared.evictAllCaches(for: source)
                        if self.currentURL.standardizedFileURL.path == source.standardizedFileURL.path {
                            self.model.resetEditingState()
                            self.canvas.setAnnotationTool(.none)
                            self.canvas.setAnnotations([])
                            self.canvas.setSelectedAnnotation(nil)
                            self.canvas.setNextStepNumber(1)
                            self.loadCurrentPage()
                        }
                        FinderHUD.showSuccess("已覆盖原图：" + destination.lastPathComponent)
                    } else {
                        FinderHUD.showSuccess("已保存副本：" + destination.lastPathComponent)
                        NSWorkspace.shared.activateFileViewerSelecting([destination])
                    }
                }
            } catch {
                if isOverwrite { try? FileManager.default.removeItem(at: tempOut) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.model.isExporting = false
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "保存图片失败"
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: "好")
                    alert.runModal()
                }
            }
        }
    }

    private func confirmDiscardChangesIfNeeded() -> Bool {
        canvas.commitActiveTextIfNeeded()
        guard model.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "当前图片有尚未保存的标注或旋转"
        alert.informativeText = "关闭或切换后未保存的修改将会丢失。"
        alert.addButton(withTitle: "另存副本…")
        alert.addButton(withTitle: "放弃修改")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            saveAsCopy()
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    // MARK: - 快捷键路由

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        // 如果焦点在文字输入框里，不拦截普通按键
        let editingText = window?.firstResponder is NSTextView
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                if confirmDiscardChangesIfNeeded() { closeWindow() }
                return true
            case "s":
                saveAsCopy()
                return true
            case "c":
                if editingText { return false }
                copyImage()
                return true
            case "z":
                if editingText { return false }
                model.onUndo?()
                return true
            case "r":
                if model.metadata?.isSVG == true { return false }
                model.onRotate?()
                return true
            case "=", "+":
                canvas.zoomIn()
                return true
            case "-":
                canvas.zoomOut()
                return true
            case "0":
                canvas.zoomToFit()
                return true
            case "1":
                canvas.zoomToActualSize()
                return true
            default:
                break
            }
        }

        if flags == [.command, .shift] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z":
                if editingText { return false }
                model.onRedo?()
                return true
            case "s":
                saveAsCopy()
                return true
            case "=", "+":
                canvas.zoomIn()
                return true
            default:
                break
            }
        }

        if editingText { return false }

        switch event.keyCode {
        case 123: // Left Arrow
            navigate(delta: -1)
            return true
        case 124: // Right Arrow
            navigate(delta: 1)
            return true
        case 49: // Space
            if model.metadata?.isAnimated == true {
                model.onTogglePlayPause?()
                return true
            }
        case 51, 117: // Backspace / Forward Delete
            if model.selectedAnnotationID != nil {
                deleteSelectedAnnotation()
                return true
            }
        case 53: // Esc
            if model.activeTool != .none {
                model.activeTool = .none
                canvas.setAnnotationTool(.none)
                return true
            }
            if model.showAnnotationBar {
                model.showAnnotationBar = false
                return true
            }
        default:
            break
        }
        return false
    }

    private func defaultWindowSize() -> NSSize {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            return NSSize(width: 1360, height: 920)
        }
        // 默认占据屏幕可见区域的大面积（约 78% 宽 × 90% 高，与常规大窗口体验一致）
        let w = min(visible.width - 36, max(900, (visible.width * 0.78).rounded()))
        let h = min(visible.height - 24, max(640, (visible.height * 0.90).rounded()))
        return NSSize(width: w, height: h)
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard confirmDiscardChangesIfNeeded() else { return false }
        closeWindow()
        return false
    }
}

private final class SaveFormatSyncTarget: NSObject {
    weak var panel: NSSavePanel?
    weak var popup: NSPopUpButton?

    init(panel: NSSavePanel, popup: NSPopUpButton) {
        self.panel = panel
        self.popup = popup
    }

    @objc func formatChanged() {
        guard let panel, let popup else { return }
        let idx = max(0, min(popup.indexOfSelectedItem, ImageExportFormat.allCases.count - 1))
        let fmt = ImageExportFormat.allCases[idx]
        panel.allowedContentTypes = [fmt.utType]
        let currentName = panel.nameFieldStringValue
        let stem = (currentName as NSString).deletingPathExtension
        let base = stem.isEmpty ? "图片副本" : stem
        panel.nameFieldStringValue = "\(base).\(fmt.fileExtension)"
    }
}
