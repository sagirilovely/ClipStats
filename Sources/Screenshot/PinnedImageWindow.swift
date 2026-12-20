import AppKit
import SwiftUI
import CoreGraphics
import UniformTypeIdentifiers

// MARK: - 钉住悬浮贴图窗口控制器

final class PinnedImageWindowController: NSObject, NSWindowDelegate {
    let id = UUID()

    private let panel: PinnedFloatingPanel
    private let canvasView: PinnedImageCanvasView
    private var toolbarPanel: NSPanel?
    private let toolbarModel = ScreenshotToolbarModel()

    private let baseImage: CGImage
    private let backingScale: CGFloat

    private var rotationQuarterTurns: Int = 0
    private var zoomScale: CGFloat = 1.0
    private let minZoomScale: CGFloat
    private var pinOpacity: CGFloat = 1.0
    private var isCollapsed: Bool = false
    private var isAlwaysOnTop: Bool = true
    private var followAllSpaces: Bool
    private var isAnnotating: Bool = false

    private var hudWork: DispatchWorkItem?

    var onClosed: ((UUID) -> Void)?
    var onCloseAllRequested: (() -> Void)?

    /// 贴图处于 100% 缩放、当前旋转状态下的逻辑尺寸（单位：pt）
    private var basePointSize: CGSize {
        let w = CGFloat(baseImage.width) / max(1.0, backingScale)
        let h = CGFloat(baseImage.height) / max(1.0, backingScale)
        let turns = ((rotationQuarterTurns % 4) + 4) % 4
        return (turns == 1 || turns == 3) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    init(baseImage: CGImage,
         annotations: [ImageAnnotation],
         initialScreenRect: CGRect,
         backingScale: CGFloat,
         followAllSpaces: Bool,
         appearance: InterfaceAppearance) {
        self.baseImage = baseImage
        self.backingScale = max(1.0, backingScale)
        self.followAllSpaces = followAllSpaces

        // 计算初始缩放比例，匹配 initialScreenRect；大图允许低于 0.2 的初始适配比例，避免首次操作跳变
        let rawW = CGFloat(baseImage.width) / max(1.0, backingScale)
        if rawW > 0, initialScreenRect.width > 0 {
            let initialFit = min(initialScreenRect.width / rawW, 5.0)
            self.zoomScale = max(0.02, initialFit)
            self.minZoomScale = min(0.2, self.zoomScale)
        } else {
            self.minZoomScale = 0.2
        }

        let panel = PinnedFloatingPanel(contentRect: initialScreenRect)
        panel.appearance = appearance.nsAppearance
        self.panel = panel

        let canvas = PinnedImageCanvasView(
            baseImage: baseImage,
            backingScale: max(1.0, backingScale),
            annotations: annotations,
            toolbarModel: toolbarModel
        )
        canvas.frame = CGRect(origin: .zero, size: initialScreenRect.size)
        canvas.autoresizingMask = [.width, .height]
        self.canvasView = canvas
        self.toolbarModel.nextStepNumber = ImageAnnotation.nextStepNumber(in: annotations)

        super.init()

        panel.delegate = self
        panel.contentView = canvas
        panel.initialFirstResponder = canvas
        panel.onKeyEvent = { [weak canvas] event in
            guard let canvas else { return false }
            return canvas.handleKeyEvent(event)
        }
        panel.isEditingTextProvider = { [weak canvas] in
            canvas?.isEditingText ?? false
        }
        panel.onCancelOperation = { [weak self] in
            guard let self else { return }
            if self.canvasView.isEditingText {
                self.canvasView.cancelTextFieldIfNeeded()
            } else if self.isAnnotating {
                self.setAnnotationMode(false)
            } else {
                self.close()
            }
        }
        panel.setFrame(initialScreenRect, display: false)
        applyWindowBehavior()

        wireCanvasCallbacks()
        wireToolbarCallbacks()
    }

    deinit {
        hudWork?.cancel()
        detachToolbar()
    }

    func show() {
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvasView)
    }

    func close() {
        canvasView.cancelTextFieldIfNeeded()
        detachToolbar()
        panel.orderOut(nil)
        panel.close()
    }

    func applyAppearance(_ appearance: InterfaceAppearance) {
        panel.appearance = appearance.nsAppearance
        toolbarPanel?.appearance = appearance.nsAppearance
    }

    // MARK: - 回调连线

    private func wireCanvasCallbacks() {
        canvasView.onDragWindow = { [weak self] delta in
            guard let self else { return }
            var origin = self.panel.frame.origin
            origin.x += delta.x
            origin.y += delta.y
            self.panel.setFrameOrigin(origin)
        }
        canvasView.onDoubleClick = { [weak self] in
            self?.toggleCollapse()
        }
        canvasView.onZoomDelta = { [weak self] factor in
            self?.adjustZoom(multiplier: factor)
        }
        canvasView.onOpacityDelta = { [weak self] delta in
            self?.adjustOpacity(delta: delta)
        }
        canvasView.onContextMenu = { [weak self] in
            self?.buildContextMenu()
        }
        canvasView.onCopyRequested = { [weak self] in self?.copyToPasteboard() }
        canvasView.onSaveRequested = { [weak self] saveAs in self?.save(showSavePanel: saveAs) }
        canvasView.onResetZoomRequested = { [weak self] in self?.resetZoom() }
        canvasView.onRotateRequested = { [weak self] in self?.rotate90CW() }
        canvasView.onToggleAnnotateRequested = { [weak self] in self?.toggleAnnotationMode() }
        canvasView.onCloseRequested = { [weak self] in self?.close() }
        canvasView.onToolbarNeedsReposition = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.repositionToolbar()
            }
        }
        canvasView.onEscape = { [weak self] in
            guard let self else { return }
            if self.isAnnotating {
                self.setAnnotationMode(false)
            } else {
                self.close()
            }
        }
    }

    private func wireToolbarCallbacks() {
        toolbarModel.onToolChange = { [weak self] _ in
            guard let self else { return }
            self.canvasView.commitTextFieldIfNeeded()
            self.canvasView.clearSelection()
            self.panel.invalidateCursorRects(for: self.canvasView)
            self.repositionToolbar()
            DispatchQueue.main.async { [weak self] in
                self?.repositionToolbar()
            }
        }
        toolbarModel.onColorChange = { [weak self] hex in
            self?.canvasView.applyColorToSelection(hex)
        }
        toolbarModel.onStrokeChange = { [weak self] _ in
            self?.canvasView.applyStrokeScaleToSelection()
        }
        toolbarModel.onStepNumberAdjusted = { [weak self] newVal in
            self?.canvasView.applyStepNumber(newVal)
        }
        toolbarModel.onDeleteSelected = { [weak self] in
            self?.canvasView.deleteSelectedAnnotation()
        }
        toolbarModel.onUndo = { [weak self] in self?.canvasView.performUndo() }
        toolbarModel.onRedo = { [weak self] in self?.canvasView.performRedo() }
        toolbarModel.onCopy = { [weak self] in self?.copyToPasteboard() }
        toolbarModel.onSave = { [weak self] shift in self?.save(showSavePanel: shift) }
        toolbarModel.onPin = { [weak self] in
            // 在贴图二次标注模式下，点「完成/退出标注」收起工具条
            self?.setAnnotationMode(false)
        }
        toolbarModel.onCancel = { [weak self] in
            self?.setAnnotationMode(false)
        }
    }

    // MARK: - 窗口行为与变换

    private func applyWindowBehavior() {
        panel.level = isAlwaysOnTop ? .floating : .normal
        if followAllSpaces {
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            panel.collectionBehavior = [.moveToActiveSpace]
        }
        toolbarPanel?.level = panel.level
        toolbarPanel?.collectionBehavior = panel.collectionBehavior
    }

    private func toggleCollapse() {
        if isAnnotating {
            setAnnotationMode(false)
        }
        isCollapsed.toggle()
        let oldFrame = panel.frame
        let newSize: CGSize
        if isCollapsed {
            let side: CGFloat = 76
            newSize = CGSize(width: side, height: side)
        } else {
            newSize = currentExpandedSize()
        }
        // 以左上角为锚点折叠/展开，位置稳定不乱跑
        let newOrigin = CGPoint(x: oldFrame.minX, y: oldFrame.maxY - newSize.height)
        let target = clampFrameToVisibleScreen(CGRect(origin: newOrigin, size: newSize))
        canvasView.isCollapsedThumbnail = isCollapsed
        panel.setFrame(target, display: true, animate: true)
        showTransientBadge(isCollapsed ? "已折叠（双击展开）" : "\(Int((zoomScale * 100).rounded()))%")
    }

    private func currentExpandedSize() -> CGSize {
        let base = basePointSize
        var w = base.width * zoomScale
        var h = base.height * zoomScale
        // 严格保持原图宽高比：仅当最长边过小无法拖动时等比放大，不对细长条单边拉伸
        let longest = max(w, h)
        if longest > 0 && longest < 28 {
            let boost = 28 / longest
            w *= boost
            h *= boost
        }
        return CGSize(
            width: max(12, w.rounded()),
            height: max(12, h.rounded())
        )
    }

    private func adjustZoom(multiplier: CGFloat) {
        guard !isCollapsed else { return }
        let next = min(max(zoomScale * multiplier, minZoomScale), 5.0)
        guard abs(next - zoomScale) > 0.001 else { return }
        zoomScale = next
        resizeKeepingCenter(to: currentExpandedSize())
        showTransientBadge("\(Int((zoomScale * 100).rounded()))%")
    }

    private func resetZoom() {
        if isCollapsed {
            isCollapsed = false
            canvasView.isCollapsedThumbnail = false
        }
        zoomScale = 1.0
        resizeKeepingCenter(to: currentExpandedSize())
        showTransientBadge("100%")
    }

    private func rotate90CW() {
        if isCollapsed {
            isCollapsed = false
            canvasView.isCollapsedThumbnail = false
        }
        canvasView.commitTextFieldIfNeeded()
        rotationQuarterTurns = (rotationQuarterTurns + 1) % 4
        canvasView.rotationQuarterTurns = rotationQuarterTurns
        resizeKeepingCenter(to: currentExpandedSize())
        showTransientBadge("已旋转 \(rotationQuarterTurns * 90)°")
    }

    private func adjustOpacity(delta: CGFloat) {
        setOpacity(pinOpacity + delta)
    }

    private func setOpacity(_ value: CGFloat) {
        let clamped = min(max(value, 0.2), 1.0)
        pinOpacity = clamped
        panel.alphaValue = clamped
        showTransientBadge("不透明度 \(Int((clamped * 100).rounded()))%")
    }

    private func resizeKeepingCenter(to newSize: CGSize) {
        let old = panel.frame
        let cx = old.midX
        let cy = old.midY
        let target = CGRect(
            x: (cx - newSize.width * 0.5).rounded(),
            y: (cy - newSize.height * 0.5).rounded(),
            width: newSize.width,
            height: newSize.height
        )
        panel.setFrame(target, display: true)
        repositionToolbar()
    }

    private func clampFrameToVisibleScreen(_ rect: CGRect) -> CGRect {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else {
            return rect
        }
        let vis = screen.visibleFrame
        var r = rect
        if r.maxX > vis.maxX { r.origin.x = vis.maxX - r.width }
        if r.minX < vis.minX { r.origin.x = vis.minX }
        if r.maxY > vis.maxY { r.origin.y = vis.maxY - r.height }
        if r.minY < vis.minY { r.origin.y = vis.minY }
        return r
    }

    private func showTransientBadge(_ text: String) {
        canvasView.transientBadgeText = text
        hudWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.canvasView.transientBadgeText = nil
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }

    // MARK: - 贴图二次标注模式（外挂子窗口工具条，小图也不截断）

    private func toggleAnnotationMode() {
        setAnnotationMode(!isAnnotating)
    }

    private func setAnnotationMode(_ enabled: Bool) {
        if enabled && isCollapsed {
            toggleCollapse()
        }
        // 退出标注时先提交未结束的文本输入，再置 isAnnotating = false 清空选中态，避免提交时重新选中残留
        if !enabled {
            canvasView.commitTextFieldIfNeeded()
        }
        isAnnotating = enabled
        canvasView.isAnnotating = enabled
        if !enabled {
            toolbarModel.activeTool = .none
            detachToolbar()
            showTransientBadge("已退出标注")
        } else {
            if toolbarModel.activeTool == .none {
                toolbarModel.activeTool = .arrow
            }
            attachToolbar()
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(canvasView)
            DispatchQueue.main.async { [weak self] in
                self?.repositionToolbar()
            }
        }
    }

    private func attachToolbar() {
        detachToolbar()
        let host = NSHostingView(rootView: PinAnnotationToolbarView(model: toolbarModel))
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize

        let tp = NSPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        tp.isOpaque = false
        tp.backgroundColor = .clear
        tp.hasShadow = false
        tp.level = panel.level
        tp.collectionBehavior = panel.collectionBehavior
        tp.hidesOnDeactivate = false
        tp.isReleasedWhenClosed = false
        tp.appearance = panel.appearance
        tp.contentView = host
        toolbarPanel = tp

        panel.addChildWindow(tp, ordered: .above)
        repositionToolbar()
        tp.orderFront(nil)
    }

    private func repositionToolbar() {
        guard let tp = toolbarPanel,
              let host = tp.contentView as? NSHostingView<PinAnnotationToolbarView> else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let pf = panel.frame
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(pf) }) ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        var x = pf.midX - size.width * 0.5
        x = max(bounds.minX + 8, min(x, bounds.maxX - size.width - 8))

        var y = pf.minY - size.height - 8
        if y < bounds.minY + 8 {
            y = pf.maxY + 8
        }
        if y + size.height > bounds.maxY - 8 {
            y = bounds.minY + 12
        }
        tp.setFrame(CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
    }

    private func detachToolbar() {
        guard let tp = toolbarPanel else { return }
        panel.removeChildWindow(tp)
        tp.orderOut(nil)
        tp.close()
        toolbarPanel = nil
    }

    // MARK: - 导出 / 复制

    private func composeCurrentImage(flattenAlphaToWhite: Bool = false) -> CGImage? {
        canvasView.commitTextFieldIfNeeded()
        return try? ImageAnnotationRenderer.composeCGImage(
            baseImage: baseImage,
            annotations: canvasView.annotations,
            rotationQuarterTurns: rotationQuarterTurns,
            maxDimension: nil,
            flattenAlphaToWhite: flattenAlphaToWhite
        )
    }

    private func copyToPasteboard() {
        guard let composed = composeCurrentImage(),
              let pngData = ImageAnnotationRenderer.encodePNGData(composed) else {
            FinderHUD.showFailure("复制贴图失败")
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        FinderHUD.showSuccess("已复制贴图到剪贴板")
    }

    private func save(showSavePanel: Bool) {
        guard let composed = composeCurrentImage() else {
            FinderHUD.showFailure("生成导出图像失败")
            return
        }
        ScreenshotCoordinator.shared.saveComposedImage(composed, showSavePanel: showSavePanel)
    }

    // MARK: - 右键菜单

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()

        menu.addItem(makeItem("复制图片", key: "c", action: #selector(menuCopy)))
        menu.addItem(makeItem("保存到默认目录", key: "s", action: #selector(menuQuickSave)))
        let saveAs = makeItem("另存为…", key: "S", action: #selector(menuSaveAs))
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(saveAs)

        let annotateTitle = isAnnotating ? "退出标注模式" : "继续标注…"
        let annotateItem = makeItem(annotateTitle, key: "e", action: #selector(menuToggleAnnotate))
        annotateItem.keyEquivalentModifierMask = []
        menu.addItem(annotateItem)

        menu.addItem(.separator())

        menu.addItem(makeItem("还原 100%", key: "0", action: #selector(menuResetZoom)))
        menu.addItem(makeItem("顺时针旋转 90°", key: "r", action: #selector(menuRotate)))
        menu.addItem(makeItem(isCollapsed ? "展开原尺寸" : "折叠为缩略图", key: "", action: #selector(menuToggleCollapse)))

        // 透明度子菜单
        let opacityParent = NSMenuItem(title: "不透明度", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for pct in [100, 85, 70, 50, 30] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(menuSelectOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            item.state = abs(Int((pinOpacity * 100).rounded()) - pct) <= 4 ? .on : .off
            opacityMenu.addItem(item)
        }
        opacityParent.submenu = opacityMenu
        menu.addItem(opacityParent)

        menu.addItem(.separator())

        let spacesItem = makeItem("跟随所有桌面空间", key: "", action: #selector(menuToggleSpaces))
        spacesItem.state = followAllSpaces ? .on : .off
        menu.addItem(spacesItem)

        let topItem = makeItem("保持窗口置顶", key: "", action: #selector(menuToggleAlwaysOnTop))
        topItem.state = isAlwaysOnTop ? .on : .off
        menu.addItem(topItem)

        menu.addItem(.separator())

        menu.addItem(makeItem("关闭此贴图", key: "w", action: #selector(menuClose)))
        menu.addItem(makeItem("关闭全部贴图", key: "", action: #selector(menuCloseAll)))

        return menu
    }

    private func makeItem(_ title: String, key: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func menuCopy() { copyToPasteboard() }
    @objc private func menuQuickSave() { save(showSavePanel: false) }
    @objc private func menuSaveAs() { save(showSavePanel: true) }
    @objc private func menuToggleAnnotate() { toggleAnnotationMode() }
    @objc private func menuResetZoom() { resetZoom() }
    @objc private func menuRotate() { rotate90CW() }
    @objc private func menuToggleCollapse() { toggleCollapse() }
    @objc private func menuClose() { close() }
    @objc private func menuCloseAll() { onCloseAllRequested?() }

    @objc private func menuSelectOpacity(_ sender: NSMenuItem) {
        setOpacity(CGFloat(sender.tag) / 100.0)
    }

    @objc private func menuToggleSpaces() {
        followAllSpaces.toggle()
        applyWindowBehavior()
    }

    @objc private func menuToggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        applyWindowBehavior()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        hudWork?.cancel()
        detachToolbar()
        onClosed?(id)
    }
}

// MARK: - 悬浮贴图 NSPanel

private final class PinnedFloatingPanel: NSPanel {
    var onKeyEvent: ((NSEvent) -> Bool)?
    var isEditingTextProvider: (() -> Bool)?
    var onCancelOperation: (() -> Void)?

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (isEditingTextProvider?() ?? false) || firstResponder is NSTextView {
            return super.performKeyEquivalent(with: event)
        }
        if onKeyEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyEvent?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelOperation?()
    }
}

// MARK: - 贴图画布（渲染 + 缩放/透明度/拖拽 + 二次标注）

private final class PinnedImageCanvasView: NSView, NSTextFieldDelegate {
    private let baseImage: CGImage
    private let backingScale: CGFloat
    private let toolbarModel: ScreenshotToolbarModel

    var annotations: [ImageAnnotation]
    var rotationQuarterTurns: Int = 0 {
        didSet { needsDisplay = true }
    }
    var isCollapsedThumbnail: Bool = false {
        didSet { needsDisplay = true }
    }
    var isAnnotating: Bool = false {
        didSet {
            if !isAnnotating {
                selectAnnotation(nil)
                draftAnnotation = nil
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    var transientBadgeText: String? {
        didSet { needsDisplay = true }
    }

    private enum InlineEditKind {
        case newText(imageOrigin: CGPoint)
        case editText(id: UUID)
        case editStepNumber(id: UUID)
    }

    private var draftAnnotation: ImageAnnotation?
    private var selectedAnnotationID: UUID?
    private var undoStack: [[ImageAnnotation]] = []
    private var redoStack: [[ImageAnnotation]] = []

    private var isDraggingWindow = false
    private var lastDragScreenPoint: CGPoint = .zero
    private var isDraggingAnnotation = false
    private var resizingHandle: AnnotationEditHandle?
    private var resizeInitialAnnotation: ImageAnnotation?
    private var didResizeAnnotation = false
    private var dragOriginImage: CGPoint = .zero
    private var dragSnapshot: [ImageAnnotation] = []
    private var didMoveAnnotation = false

    private var activeTextField: NSTextField?
    private var activeInlineEdit: InlineEditKind?

    var onDragWindow: ((CGPoint) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onZoomDelta: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onContextMenu: (() -> NSMenu?)?
    var onCopyRequested: (() -> Void)?
    var onSaveRequested: ((Bool) -> Void)?
    var onResetZoomRequested: (() -> Void)?
    var onRotateRequested: (() -> Void)?
    var onToggleAnnotateRequested: (() -> Void)?
    var onToolbarNeedsReposition: (() -> Void)?
    var onCloseRequested: (() -> Void)?
    var onEscape: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var isEditingText: Bool { activeTextField != nil }

    private var imageSize: CGSize {
        CGSize(width: baseImage.width, height: baseImage.height)
    }

    init(baseImage: CGImage,
         backingScale: CGFloat,
         annotations: [ImageAnnotation],
         toolbarModel: ScreenshotToolbarModel) {
        self.baseImage = baseImage
        self.backingScale = backingScale
        self.annotations = annotations
        self.toolbarModel = toolbarModel
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    func clearSelection() {
        selectAnnotation(nil)
        needsDisplay = true
    }

    private func selectAnnotation(_ id: UUID?) {
        let hadBar = toolbarModel.showsSecondaryBar
        let hadStep = toolbarModel.selectedStepNumber != nil
        let hadSelected = toolbarModel.hasSelectedAnnotation
        let hadColor = toolbarModel.showsColorPicker
        selectedAnnotationID = id
        toolbarModel.hasSelectedAnnotation = (id != nil)
        if let id, let item = annotations.first(where: { $0.id == id }) {
            if case .step(_, _, let num, _) = item.kind {
                toolbarModel.selectedStepNumber = num
            } else {
                toolbarModel.selectedStepNumber = nil
            }
            toolbarModel.selectedAnnotationSupportsColor = item.supportsColor
            if item.supportsColor {
                toolbarModel.activeColorHex = item.colorHex
            }
        } else {
            toolbarModel.selectedStepNumber = nil
            toolbarModel.selectedAnnotationSupportsColor = true
        }
        if hadBar != toolbarModel.showsSecondaryBar
            || hadStep != (toolbarModel.selectedStepNumber != nil)
            || hadSelected != toolbarModel.hasSelectedAnnotation
            || hadColor != toolbarModel.showsColorPicker {
            onToolbarNeedsReposition?()
        }
    }

    func applyColorToSelection(_ hex: UInt32) {
        syncActiveTextFieldColor()
        if let sel = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == sel }),
           annotations[idx].supportsColor,
           annotations[idx].colorHex != hex {
            pushUndoSnapshot()
            annotations[idx].colorHex = hex
            redoStack.removeAll()
            syncUndoState()
            needsDisplay = true
        }
    }

    func applyStrokeScaleToSelection() {
        if let sel = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == sel }) {
            var updated = annotations[idx]
            updated.applyStrokeScale(
                lineWidth: 2.6 * backingScale * toolbarModel.strokeScale,
                fontSize: 15.0 * backingScale * toolbarModel.strokeScale,
                stepRadius: 11.5 * backingScale * toolbarModel.strokeScale,
                mosaicBlock: 8.0 * backingScale * toolbarModel.strokeScale,
                blurRadius: 9.0 * backingScale * toolbarModel.strokeScale
            )
            guard updated != annotations[idx] else { return }
            pushUndoSnapshot()
            annotations[idx] = updated
            redoStack.removeAll()
            syncUndoState()
            needsDisplay = true
        }
    }

    func applyStepNumber(_ newVal: Int) {
        cancelTextFieldIfNeeded()
        let clamped = max(0, min(999, newVal))
        if let sel = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == sel }),
           case .step(_, _, let oldNum, _) = annotations[idx].kind {
            guard oldNum != clamped else { return }
            pushUndoSnapshot()
            annotations[idx].updateStepNumber(clamped)
            toolbarModel.selectedStepNumber = clamped
            toolbarModel.nextStepNumber = min(999, clamped + 1)
            redoStack.removeAll()
            syncUndoState()
            needsDisplay = true
        } else {
            toolbarModel.nextStepNumber = clamped
        }
    }

    func deleteSelectedAnnotation() {
        cancelTextFieldIfNeeded()
        guard let sel = selectedAnnotationID else { return }
        pushUndoSnapshot()
        annotations.removeAll { $0.id == sel }
        selectAnnotation(nil)
        toolbarModel.nextStepNumber = ImageAnnotation.nextStepNumber(in: annotations)
        redoStack.removeAll()
        syncUndoState()
        needsDisplay = true
    }

    func syncActiveTextFieldColor() {
        guard let field = activeTextField else { return }
        let sample = ImageAnnotation(kind: .text(origin: .zero, text: "", fontSize: 16),
                                     colorHex: toolbarModel.activeColorHex)
        field.textColor = sample.nsColor
        field.backgroundColor = sample.isLightColor
            ? NSColor.black.withAlphaComponent(0.76)
            : NSColor.white.withAlphaComponent(0.90)
    }

    // MARK: - 旋转坐标映射（原图左上角像素坐标 ↔ 当前视图 flipped 点坐标）

    private func imageToViewTransform() -> CGAffineTransform {
        let vw = max(1, bounds.width)
        let vh = max(1, bounds.height)
        let iw = max(1, imageSize.width)
        let ih = max(1, imageSize.height)
        let turns = ((rotationQuarterTurns % 4) + 4) % 4
        switch turns {
        case 1:
            return CGAffineTransform.identity
                .translatedBy(x: vw, y: 0)
                .rotated(by: .pi / 2)
                .scaledBy(x: vh / iw, y: vw / ih)
        case 2:
            return CGAffineTransform.identity
                .translatedBy(x: vw, y: vh)
                .rotated(by: .pi)
                .scaledBy(x: vw / iw, y: vh / ih)
        case 3:
            return CGAffineTransform.identity
                .translatedBy(x: 0, y: vh)
                .rotated(by: -.pi / 2)
                .scaledBy(x: vh / iw, y: vw / ih)
        default:
            return CGAffineTransform(scaleX: vw / iw, y: vh / ih)
        }
    }

    private func viewToImage(_ pt: CGPoint) -> CGPoint {
        pt.applying(imageToViewTransform().inverted())
    }

    private func imageToView(_ pt: CGPoint) -> CGPoint {
        pt.applying(imageToViewTransform())
    }

    private func handlePixelScale() -> CGFloat {
        let t = imageToViewTransform()
        let viewScale = max(0.05, hypot(t.a, t.b))
        return 1.0 / viewScale
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let cornerRadius: CGFloat = isCollapsedThumbnail ? 14 : 6
        let clipPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        if isCollapsedThumbnail {
            // 折叠缩略图：居中裁切填充（aspect fill）
            drawCollapsedThumbnail(in: ctx)
        } else {
            // 正常展开态：按旋转矩阵绘制原图 + 矢量标注
            ctx.saveGState()
            ctx.concatenate(imageToViewTransform())

            // 原图（局部翻转 y 适配 CGContext.draw）
            ctx.saveGState()
            ctx.translateBy(x: 0, y: imageSize.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(baseImage, in: CGRect(origin: .zero, size: imageSize))
            ctx.restoreGState()

            let all = draftAnnotation.map { annotations + [$0] } ?? annotations
            if !all.isEmpty {
                ImageAnnotationRenderer.draw(
                    annotations: all,
                    selectedID: isAnnotating ? selectedAnnotationID : nil,
                    handlePixelScale: handlePixelScale(),
                    in: ctx,
                    imageSize: imageSize,
                    sourceImage: baseImage
                )
            }
            ctx.restoreGState()
        }

        // 临时缩放 / 透明度胶囊提示
        if let badge = transientBadgeText {
            drawTransientBadge(badge, in: ctx)
        }

        ctx.restoreGState()

        // 极细外描边（标注模式用强调蓝，常规态用柔和白/灰保证白底截屏也可见边缘）
        ctx.saveGState()
        if isAnnotating {
            ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.92))
            ctx.setLineWidth(2.0)
        } else {
            ctx.setStrokeColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.55, alpha: 0.45))
            ctx.setLineWidth(1.0)
        }
        let strokePath = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(strokePath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawCollapsedThumbnail(in ctx: CGContext) {
        let turns = ((rotationQuarterTurns % 4) + 4) % 4
        let rotatedSize = (turns == 1 || turns == 3)
            ? CGSize(width: CGFloat(baseImage.height), height: CGFloat(baseImage.width))
            : CGSize(width: CGFloat(baseImage.width), height: CGFloat(baseImage.height))
        guard rotatedSize.width > 0, rotatedSize.height > 0 else { return }

        let scale = max(bounds.width / rotatedSize.width, bounds.height / rotatedSize.height)
        let drawW = rotatedSize.width * scale
        let drawH = rotatedSize.height * scale
        let offsetX = (bounds.width - drawW) * 0.5
        let offsetY = (bounds.height - drawH) * 0.5

        ctx.saveGState()
        ctx.translateBy(x: offsetX, y: offsetY)
        let iw = CGFloat(baseImage.width)
        let ih = CGFloat(baseImage.height)
        switch turns {
        case 1:
            ctx.concatenate(CGAffineTransform.identity.translatedBy(x: drawW, y: 0).rotated(by: .pi / 2).scaledBy(x: drawH / iw, y: drawW / ih))
        case 2:
            ctx.concatenate(CGAffineTransform.identity.translatedBy(x: drawW, y: drawH).rotated(by: .pi).scaledBy(x: drawW / iw, y: drawH / ih))
        case 3:
            ctx.concatenate(CGAffineTransform.identity.translatedBy(x: 0, y: drawH).rotated(by: -.pi / 2).scaledBy(x: drawH / iw, y: drawW / ih))
        default:
            ctx.concatenate(CGAffineTransform(scaleX: drawW / iw, y: drawH / ih))
        }
        ctx.translateBy(x: 0, y: ih)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        ctx.restoreGState()

        // 右下角白色图钉小徽章（使用 paletteColors 着白色 + respectFlipped: true 保证正向清晰）
        let badge = CGRect(x: bounds.width - 22, y: bounds.height - 22, width: 16, height: 16)
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.78))
        ctx.fillEllipse(in: badge)
        if let sym = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            let whitePin = sym.withSymbolConfiguration(cfg) ?? sym
            whitePin.draw(in: badge.insetBy(dx: 3.5, dy: 3.5), from: .zero, operation: .sourceOver,
                          fraction: 1.0, respectFlipped: true, hints: nil)
        }
    }

    private func drawTransientBadge(_ text: String, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let nsStr = text as NSString
        let size = nsStr.size(withAttributes: attrs)
        let padX: CGFloat = 9
        let padY: CGFloat = 4
        let pw = min(bounds.width - 12, size.width + padX * 2)
        let ph = size.height + padY * 2
        let rect = CGRect(x: (bounds.width - pw) * 0.5, y: max(8, bounds.height - ph - 10),
                          width: pw, height: ph)
        let path = CGPath(roundedRect: rect, cornerWidth: ph * 0.5, cornerHeight: ph * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 0.78))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
        nsStr.draw(at: CGPoint(x: rect.minX + (pw - size.width) * 0.5, y: rect.minY + padY), withAttributes: attrs)
    }

    // MARK: - 光标与菜单

    override func resetCursorRects() {
        super.resetCursorRects()
        if isAnnotating && toolbarModel.activeTool != .none {
            addCursorRect(bounds, cursor: toolbarModel.activeTool == .text ? .iBeam : .crosshair)
        } else {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?()
    }

    // MARK: - 鼠标与滚轮

    override func scrollWheel(with event: NSEvent) {
        let rawDelta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.06
        guard abs(rawDelta) > 0.0005 else { return }
        if event.modifierFlags.contains(.option) {
            onOpacityDelta?(rawDelta)
        } else {
            let factor = exp(min(max(rawDelta, -0.35), 0.35))
            onZoomDelta?(factor)
        }
    }

    override func magnify(with event: NSEvent) {
        let factor = 1.0 + event.magnification
        if factor > 0.1 {
            onZoomDelta?(factor)
        }
    }

    override func mouseDown(with event: NSEvent) {
        commitTextFieldIfNeeded()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        let viewPt = convert(event.locationInWindow, from: nil)

        // 正在贴图二次标注（优先手柄缩放 / 双击改序号或文字 / 拖边框移动 / 空白处新画）
        if isAnnotating && !isCollapsedThumbnail {
            let imgPt = viewToImage(viewPt)
            let pScale = handlePixelScale()

            // 1) 当前选中标注的控制手柄
            if let sel = selectedAnnotationID,
               let item = annotations.first(where: { $0.id == sel }),
               let handle = item.hitTestHandle(at: imgPt, tolerance: 10 * pScale) {
                resizingHandle = handle
                resizeInitialAnnotation = item
                dragSnapshot = annotations
                didResizeAnnotation = false
                needsDisplay = true
                return
            }

            // 2) 双击已有序号或文字标注（限定 .step/.text，防止被空心框遮挡）→ 就地修改数字或文本
            if event.clickCount == 2,
               let hit = annotations.last(where: { item in
                   switch item.kind {
                   case .step, .text:
                       return item.hitTestBody(at: imgPt, tolerance: 8 * pScale, hollowInterior: false)
                   default:
                       return false
                   }
               }) {
                if case .step(let center, _, let number, _) = hit.kind {
                    selectAnnotation(hit.id)
                    beginStepNumberInput(for: hit.id, currentNumber: number, atViewPoint: imageToView(center))
                    return
                }
                if case .text(_, let text, let fontSize) = hit.kind {
                    selectAnnotation(hit.id)
                    let box = hit.boundingBox
                    beginEditExistingText(for: hit.id, currentText: text, fontSize: fontSize,
                                          centeredAtViewPoint: imageToView(CGPoint(x: box.midX, y: box.midY)))
                    return
                }
            }

            // 3) 命中已有标注边框/主体 → 选中并直接移动
            if let hit = annotations.last(where: { $0.hitTestBody(at: imgPt, tolerance: 7 * pScale, hollowInterior: true) }) {
                selectAnnotation(hit.id)
                isDraggingAnnotation = true
                dragOriginImage = imgPt
                dragSnapshot = annotations
                didMoveAnnotation = false
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }

            // 4) 若激活了绘制工具 → 绘制新标注
            if toolbarModel.activeTool != .none {
                selectAnnotation(nil)
                if toolbarModel.activeTool == .text {
                    beginTextInput(atViewPoint: viewPt, imageOrigin: imgPt)
                    return
                }
                dragOriginImage = imgPt
                let lw = 2.6 * backingScale * toolbarModel.strokeScale
                switch toolbarModel.activeTool {
                case .arrow:
                    draftAnnotation = ImageAnnotation(kind: .arrow(start: imgPt, end: imgPt),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .rectangle:
                    draftAnnotation = ImageAnnotation(kind: .rectangle(rect: CGRect(origin: imgPt, size: .zero)),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .ellipse:
                    draftAnnotation = ImageAnnotation(kind: .ellipse(rect: CGRect(origin: imgPt, size: .zero)),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .freehand:
                    draftAnnotation = ImageAnnotation(kind: .freehand(points: [imgPt], isHighlighter: false),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .highlighter:
                    draftAnnotation = ImageAnnotation(kind: .freehand(points: [imgPt], isHighlighter: true),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .mosaic:
                    let block = 8.0 * backingScale * toolbarModel.strokeScale
                    draftAnnotation = ImageAnnotation(kind: .mosaic(rect: CGRect(origin: imgPt, size: .zero), blockSize: block),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .blur:
                    let radius = 9.0 * backingScale * toolbarModel.strokeScale
                    draftAnnotation = ImageAnnotation(kind: .blur(rect: CGRect(origin: imgPt, size: .zero), radius: radius),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .step:
                    let radius = 11.5 * backingScale * toolbarModel.strokeScale
                    let nextNum = toolbarModel.nextStepNumber
                    draftAnnotation = ImageAnnotation(kind: .step(center: imgPt, pointer: nil, number: nextNum, radius: radius),
                                                      colorHex: toolbarModel.activeColorHex, lineWidth: lw)
                case .none, .text:
                    break
                }
                needsDisplay = true
                return
            }

            selectAnnotation(nil)
            needsDisplay = true
        }

        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }

        isDraggingWindow = true
        lastDragScreenPoint = NSEvent.mouseLocation
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        if isDraggingWindow {
            let now = NSEvent.mouseLocation
            let delta = CGPoint(x: now.x - lastDragScreenPoint.x, y: now.y - lastDragScreenPoint.y)
            lastDragScreenPoint = now
            onDragWindow?(delta)
            return
        }

        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = viewToImage(viewPt)

        if let handle = resizingHandle, let initial = resizeInitialAnnotation, let sel = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == sel }) {
            annotations[idx].applyHandleDrag(handle, to: imgPt, initial: initial, shiftHeld: event.modifierFlags.contains(.shift))
            didResizeAnnotation = true
            needsDisplay = true
            return
        }

        if isDraggingAnnotation, let sel = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == sel }) {
            annotations[idx].translate(dx: imgPt.x - dragOriginImage.x, dy: imgPt.y - dragOriginImage.y)
            dragOriginImage = imgPt
            didMoveAnnotation = true
            needsDisplay = true
            return
        }

        guard var current = draftAnnotation else { return }
        let rect = CGRect(
            x: min(dragOriginImage.x, imgPt.x),
            y: min(dragOriginImage.y, imgPt.y),
            width: abs(imgPt.x - dragOriginImage.x),
            height: abs(imgPt.y - dragOriginImage.y)
        )
        switch current.kind {
        case .arrow(let start, _):
            current.kind = .arrow(start: start, end: imgPt)
        case .rectangle:
            current.kind = .rectangle(rect: rect)
        case .ellipse:
            current.kind = .ellipse(rect: rect)
        case .freehand(var pts, let hl):
            if let last = pts.last, hypot(imgPt.x - last.x, imgPt.y - last.y) >= 1.5 {
                pts.append(imgPt)
                current.kind = .freehand(points: pts, isHighlighter: hl)
            }
        case .mosaic(_, let block):
            current.kind = .mosaic(rect: rect, blockSize: block)
        case .blur(_, let radius):
            current.kind = .blur(rect: rect, radius: radius)
        case .step(let center, _, let num, let radius):
            let dist = hypot(imgPt.x - center.x, imgPt.y - center.y)
            current.kind = .step(center: center,
                                 pointer: dist > radius * 1.15 ? imgPt : nil,
                                 number: num,
                                 radius: radius)
        case .text:
            break
        }
        draftAnnotation = current
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingWindow {
            isDraggingWindow = false
            NSCursor.openHand.set()
            return
        }

        if resizingHandle != nil {
            resizingHandle = nil
            resizeInitialAnnotation = nil
            if didResizeAnnotation {
                pushUndoSnapshot(dragSnapshot)
                redoStack.removeAll()
                syncUndoState()
            }
            didResizeAnnotation = false
            return
        }

        if isDraggingAnnotation {
            isDraggingAnnotation = false
            if didMoveAnnotation {
                pushUndoSnapshot(dragSnapshot)
                redoStack.removeAll()
                syncUndoState()
            }
            didMoveAnnotation = false
            window?.invalidateCursorRects(for: self)
            return
        }

        guard let finished = draftAnnotation else { return }
        draftAnnotation = nil
        if isMeaningful(finished) {
            pushUndoSnapshot()
            annotations.append(finished)
            selectAnnotation(finished.id)
            if case .step(_, _, let placedNum, _) = finished.kind {
                toolbarModel.nextStepNumber = min(999, placedNum + 1)
            }
            redoStack.removeAll()
            syncUndoState()
        }
        needsDisplay = true
    }

    private func isMeaningful(_ item: ImageAnnotation) -> Bool {
        switch item.kind {
        case .arrow(let s, let e): return hypot(e.x - s.x, e.y - s.y) >= 4
        case .rectangle(let r), .ellipse(let r), .mosaic(let r, _), .blur(let r, _):
            return r.width >= 4 && r.height >= 4
        case .freehand(let pts, _): return pts.count >= 2
        case .text(_, let t, _): return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .step: return true
        }
    }

    // MARK: - 快捷键与撤销

    override func keyDown(with event: NSEvent) {
        if handleKeyEvent(event) { return }
        super.keyDown(with: event)
    }

    @discardableResult
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = event.keyCode

        if code == 53 { // Esc
            if activeTextField != nil {
                cancelTextFieldIfNeeded()
            } else {
                onEscape?()
            }
            return true
        }
        if flags == .command && (chars == "w" || code == 13) {
            onCloseRequested?()
            return true
        }
        if flags == .command && (chars == "c" || code == 8) {
            onCopyRequested?()
            return true
        }
        if (flags == .command || flags == [.command, .shift]) && (chars == "s" || code == 1) {
            onSaveRequested?(flags.contains(.shift))
            return true
        }
        if flags == .command && (chars == "0" || code == 29) {
            onResetZoomRequested?()
            return true
        }
        if flags == .command && (chars == "r" || code == 15) {
            onRotateRequested?()
            return true
        }
        if flags == .command && (chars == "z" || code == 6) {
            performUndo()
            return true
        }
        if flags == [.command, .shift] && (chars == "z" || code == 6) {
            performRedo()
            return true
        }
        if (flags.isEmpty || flags == .command) && (chars == "e" || code == 14) {
            onToggleAnnotateRequested?()
            return true
        }
        if isAnnotating, (code == 51 || code == 117), selectedAnnotationID != nil {
            deleteSelectedAnnotation()
            return true
        }

        return false
    }

    private func pushUndoSnapshot(_ snapshot: [ImageAnnotation]? = nil) {
        undoStack.append(snapshot ?? annotations)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    func performUndo() {
        cancelTextFieldIfNeeded()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = prev
        selectAnnotation(nil)
        toolbarModel.nextStepNumber = ImageAnnotation.nextStepNumber(in: annotations)
        syncUndoState()
        needsDisplay = true
    }

    func performRedo() {
        cancelTextFieldIfNeeded()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        selectAnnotation(nil)
        toolbarModel.nextStepNumber = ImageAnnotation.nextStepNumber(in: annotations)
        syncUndoState()
        needsDisplay = true
    }

    private func syncUndoState() {
        toolbarModel.canUndo = !undoStack.isEmpty
        toolbarModel.canRedo = !redoStack.isEmpty
    }

    // MARK: - 文字与序号就地输入/编辑

    private func beginTextInput(atViewPoint viewPoint: CGPoint, imageOrigin: CGPoint) {
        commitTextFieldIfNeeded()
        let imgFontSize = 15.0 * backingScale * toolbarModel.strokeScale
        let t = imageToViewTransform()
        let viewScale = hypot(t.a, t.b)
        let screenFontSize = min(max(12, imgFontSize * viewScale), 30)

        let fieldW = min(220, max(56, bounds.width - 12))
        let fieldH = min(bounds.height - 8, screenFontSize * 1.55 + 8)
        let x = min(max(6, viewPoint.x), max(6, bounds.width - fieldW - 6))
        let y = min(max(4, viewPoint.y), max(4, bounds.height - fieldH - 4))

        let sample = ImageAnnotation(kind: .text(origin: imageOrigin, text: "", fontSize: imgFontSize),
                                     colorHex: toolbarModel.activeColorHex)
        let field = NSTextField(frame: CGRect(x: x, y: y, width: fieldW, height: fieldH))
        field.font = NSFont.systemFont(ofSize: screenFontSize, weight: .semibold)
        field.textColor = sample.nsColor
        field.backgroundColor = sample.isLightColor
            ? NSColor.black.withAlphaComponent(0.76)
            : NSColor.white.withAlphaComponent(0.90)
        field.drawsBackground = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.placeholderString = "输入文字，↩ 确认"
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        activeTextField = field
        activeInlineEdit = .newText(imageOrigin: viewToImage(CGPoint(x: x + 4, y: y + 4)))
    }

    private func beginEditExistingText(for id: UUID, currentText: String, fontSize imgFontSize: CGFloat, centeredAtViewPoint centerPoint: CGPoint) {
        commitTextFieldIfNeeded()
        let t = imageToViewTransform()
        let viewScale = hypot(t.a, t.b)
        let screenFontSize = min(max(12, imgFontSize * viewScale), 30)

        let fieldW = min(220, max(56, bounds.width - 12))
        let fieldH = min(bounds.height - 8, screenFontSize * 1.55 + 8)
        let x = min(max(6, centerPoint.x - fieldW * 0.5), max(6, bounds.width - fieldW - 6))
        let y = min(max(4, centerPoint.y - fieldH * 0.5), max(4, bounds.height - fieldH - 4))

        let colorHex = annotations.first(where: { $0.id == id })?.colorHex ?? toolbarModel.activeColorHex
        let sample = ImageAnnotation(kind: .text(origin: .zero, text: currentText, fontSize: imgFontSize), colorHex: colorHex)
        let field = NSTextField(frame: CGRect(x: x, y: y, width: fieldW, height: fieldH))
        field.stringValue = currentText
        field.font = NSFont.systemFont(ofSize: screenFontSize, weight: .semibold)
        field.textColor = sample.nsColor
        field.backgroundColor = sample.isLightColor
            ? NSColor.black.withAlphaComponent(0.76)
            : NSColor.white.withAlphaComponent(0.90)
        field.drawsBackground = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        activeTextField = field
        activeInlineEdit = .editText(id: id)
    }

    private func beginStepNumberInput(for id: UUID, currentNumber: Int, atViewPoint viewPoint: CGPoint) {
        commitTextFieldIfNeeded()
        let fieldW: CGFloat = min(62, max(42, bounds.width - 8))
        let fieldH: CGFloat = min(28, max(22, bounds.height - 8))
        let x = min(max(4, viewPoint.x - fieldW * 0.5), max(4, bounds.width - fieldW - 4))
        let y = min(max(4, viewPoint.y - fieldH * 0.5), max(4, bounds.height - fieldH - 4))

        let field = NSTextField(frame: CGRect(x: x, y: y, width: fieldW, height: fieldH))
        field.stringValue = "\(currentNumber)"
        field.alignment = .center
        field.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        field.drawsBackground = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        activeTextField = field
        activeInlineEdit = .editStepNumber(id: id)
    }

    func commitTextFieldIfNeeded() {
        guard let field = activeTextField else { return }
        let editKind = activeInlineEdit
        activeTextField = nil
        activeInlineEdit = nil
        let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        guard let editKind else { return }

        switch editKind {
        case .newText(let imageOrigin):
            guard !raw.isEmpty else { return }
            pushUndoSnapshot()
            let imgFontSize = 15.0 * backingScale * toolbarModel.strokeScale
            let item = ImageAnnotation(
                kind: .text(origin: imageOrigin, text: raw, fontSize: imgFontSize),
                colorHex: toolbarModel.activeColorHex,
                lineWidth: 2.6 * backingScale * toolbarModel.strokeScale
            )
            annotations.append(item)
            selectAnnotation(item.id)
            redoStack.removeAll()
            syncUndoState()
            needsDisplay = true

        case .editText(let id):
            guard !raw.isEmpty, let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
            if case .text(_, let oldText, _) = annotations[idx].kind, oldText == raw { return }
            pushUndoSnapshot()
            annotations[idx].updateText(raw)
            redoStack.removeAll()
            syncUndoState()
            needsDisplay = true

        case .editStepNumber(let id):
            guard let num = Int(raw), let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
            let clamped = max(0, min(999, num))
            if case .step(_, _, let oldNum, _) = annotations[idx].kind, oldNum == clamped { return }
            pushUndoSnapshot()
            annotations[idx].updateStepNumber(clamped)
            toolbarModel.selectedStepNumber = clamped
            toolbarModel.nextStepNumber = min(999, clamped + 1)
            redoStack.removeAll()
            syncUndoState()
            needsDisplay = true
        }
    }

    func cancelTextFieldIfNeeded() {
        guard let field = activeTextField else { return }
        activeTextField = nil
        activeInlineEdit = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitTextFieldIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelTextFieldIfNeeded()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitTextFieldIfNeeded()
    }
}

// MARK: - 贴图二次标注子窗口工具条

private struct PinAnnotationToolbarView: View {
    @ObservedObject var model: ScreenshotToolbarModel

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            HStack(spacing: 4) {
                Button {
                    model.activeTool = .none
                    model.onToolChange?(.none)
                } label: {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(model.activeTool == .none ? Color.white : Color.primary)
                        .frame(width: 25, height: 25)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(model.activeTool == .none ? Color.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("选择/移动/缩放标注")

                ForEach(ScreenshotToolbarModel.screenshotTools) { tool in
                    let active = model.activeTool == tool
                    Button {
                        let next: ImageAnnotationTool = active ? .none : tool
                        model.activeTool = next
                        model.onToolChange?(next)
                    } label: {
                        Image(systemName: tool.symbolName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .frame(width: 25, height: 25)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? Color.accentColor : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                }

                Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 15).padding(.horizontal, 2)

                Button { model.onUndo?() } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(model.canUndo ? Color.primary : Color.secondary.opacity(0.35))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(!model.canUndo)
                .help("撤销 (⌘Z)")

                Button { model.onRedo?() } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(model.canRedo ? Color.primary : Color.secondary.opacity(0.35))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(!model.canRedo)
                .help("重做 (⇧⌘Z)")

                Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 15).padding(.horizontal, 2)

                Button { model.onCopy?() } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("复制标注后的贴图 (⌘C)")

                Button {
                    model.onSave?(NSEvent.modifierFlags.contains(.shift))
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("保存 (⌘S，按住 ⇧ 另存为)")

                Button { model.onCancel?() } label: {
                    Text("完成")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("退出标注模式 (⎋ / E)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.24), radius: 12, y: 4)

            if model.showsSecondaryBar {
                HStack(spacing: 8) {
                    if model.showsColorPicker {
                        HStack(spacing: 5) {
                            ForEach(ImageAnnotationColor.presets) { preset in
                                Button {
                                    model.activeColorHex = preset.hex
                                    model.onColorChange?(preset.hex)
                                } label: {
                                    Circle()
                                        .fill(Color(nsColor: preset.nsColor))
                                        .frame(width: 14, height: 14)
                                        .overlay(
                                            Circle().strokeBorder(
                                                model.activeColorHex == preset.hex ? Color.accentColor : Color.primary.opacity(0.25),
                                                lineWidth: model.activeColorHex == preset.hex ? 2.0 : 0.8
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(preset.name)
                            }
                        }
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 14)
                    }

                    HStack(spacing: 5) {
                        pinStrokeDot(0.68, 6, "细")
                        pinStrokeDot(1.0, 8.5, "中")
                        pinStrokeDot(1.55, 11, "粗")
                    }

                    if model.activeTool == .step || model.selectedStepNumber != nil {
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 14)
                        pinStepStepper
                    }

                    if model.hasSelectedAnnotation {
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 14)
                        Button { model.onDeleteSelected?() } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.red)
                                .frame(width: 20, height: 18)
                        }
                        .buttonStyle(.plain)
                        .help("删除选中标注 (⌫)")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            }
        }
        .fixedSize()
    }

    private var pinStepStepper: some View {
        let value = model.selectedStepNumber ?? model.nextStepNumber
        return HStack(spacing: 4) {
            Text(model.selectedStepNumber != nil ? "序号" : "下一")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Button { model.onStepNumberAdjusted?(max(0, value - 1)) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 17, height: 17)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(value <= 0)

            Text("\(value)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(minWidth: 20)

            Button { model.onStepNumberAdjusted?(min(999, value + 1)) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 17, height: 17)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(value >= 999)
        }
    }

    private func pinStrokeDot(_ scale: CGFloat, _ diameter: CGFloat, _ label: String) -> some View {
        let selected = abs(model.strokeScale - scale) < 0.05
        return Button {
            model.strokeScale = scale
            model.onStrokeChange?(scale)
        } label: {
            Circle()
                .fill(selected ? Color.accentColor : Color.primary.opacity(0.42))
                .frame(width: diameter, height: diameter)
                .frame(width: 17, height: 17)
                .background(Circle().fill(selected ? Color.accentColor.opacity(0.16) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(label)
    }
}
