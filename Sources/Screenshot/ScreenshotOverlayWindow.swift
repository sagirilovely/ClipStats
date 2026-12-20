import AppKit
import SwiftUI
import CoreGraphics

// MARK: - 选区输出与动作

struct ScreenshotSelectionOutput {
    /// 裁剪后的原图（未叠加标注，保留原生 Retina 分辨率，供贴图二次标注或高清导出）
    let croppedBaseImage: CGImage
    /// 已平移到裁剪图左上角原点的矢量标注列表
    let annotations: [ImageAnnotation]
    /// 选区在 AppKit 全局屏幕坐标系中的矩形（用于原地无缝钉住悬浮）
    let screenRect: CGRect
    let backingScale: CGFloat
}

enum ScreenshotAction {
    case copy(ScreenshotSelectionOutput)
    case save(ScreenshotSelectionOutput, showSavePanel: Bool)
    case pin(ScreenshotSelectionOutput)
    case copyColor(String)
    case cancel
}

// MARK: - 多屏冻结会话

final class ScreenshotOverlaySession {
    private var panels: [ScreenshotOverlayPanel] = []
    private var onComplete: ((ScreenshotAction) -> Void)?
    private var finished = false

    init(displays: [CapturedDisplay],
         detectWindows: Bool,
         showMagnifier: Bool,
         appearance: InterfaceAppearance,
         onComplete: @escaping (ScreenshotAction) -> Void) {
        self.onComplete = onComplete

        let mouse = NSEvent.mouseLocation
        var initialKeyPanel: ScreenshotOverlayPanel?

        for display in displays {
            let panel = ScreenshotOverlayPanel(
                display: display,
                detectWindows: detectWindows,
                showMagnifier: showMagnifier,
                appearance: appearance
            )
            panel.canvasView.onAction = { [weak self] action in
                self?.complete(action)
            }
            panel.canvasView.onHoverDisplay = { [weak self, weak panel] in
                guard let self, let panel else { return }
                // 只有在全部屏幕都没有正在进行的选区时，鼠标划入另一屏才切换激活屏；绝不清空其他屏选区
                guard !self.panels.contains(where: { $0.canvasView.hasActiveSelection }) else { return }
                for other in self.panels where other !== panel {
                    other.canvasView.clearHoverOnly()
                }
                if !panel.isKeyWindow {
                    panel.makeKeyAndOrderFront(nil)
                    panel.makeFirstResponder(panel.canvasView)
                }
            }
            panel.canvasView.onBeginInteraction = { [weak self, weak panel] in
                guard let self, let panel else { return }
                for other in self.panels where other !== panel {
                    other.canvasView.clearInactiveDisplayState()
                }
                if !panel.isKeyWindow {
                    panel.makeKeyAndOrderFront(nil)
                }
                if !panel.canvasView.isEditingText {
                    panel.makeFirstResponder(panel.canvasView)
                }
            }
            panels.append(panel)
            if display.screenFrame.contains(mouse) {
                initialKeyPanel = panel
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        for panel in panels {
            panel.orderFrontRegardless()
        }
        if let keyPanel = initialKeyPanel ?? panels.first {
            keyPanel.makeKeyAndOrderFront(nil)
            keyPanel.makeFirstResponder(keyPanel.canvasView)
        }
    }

    func cancel() {
        complete(.cancel)
    }

    private func complete(_ action: ScreenshotAction) {
        guard !finished else { return }
        finished = true
        let callback = onComplete
        onComplete = nil

        for panel in panels {
            panel.canvasView.cancelTextFieldIfNeeded()
            panel.orderOut(nil)
        }
        panels.removeAll()
        NSCursor.arrow.set()
        callback?(action)
    }
}

// MARK: - 单屏全屏冻结窗口

final class ScreenshotOverlayPanel: NSPanel {
    let canvasView: ScreenshotOverlayCanvasView

    init(display: CapturedDisplay,
         detectWindows: Bool,
         showMagnifier: Bool,
         appearance: InterfaceAppearance) {
        canvasView = ScreenshotOverlayCanvasView(
            display: display,
            detectWindows: detectWindows,
            showMagnifier: showMagnifier
        )
        super.init(
            contentRect: display.screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        self.appearance = appearance.nsAppearance

        // 确保覆盖目标显示器的准确全局坐标（多屏环境下显式 setFrame）
        setFrame(display.screenFrame, display: false)
        canvasView.frame = NSRect(origin: .zero, size: display.screenFrame.size)
        canvasView.autoresizingMask = [.width, .height]
        contentView = canvasView
        initialFirstResponder = canvasView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 正在输文字标注时放行标准编辑快捷键（⌘C/⌘V/⌘X/⌘A/⌘Z）给输入框
        if canvasView.isEditingText || firstResponder is NSTextView {
            return super.performKeyEquivalent(with: event)
        }
        if canvasView.handleKeyEvent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if canvasView.handleKeyEvent(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if canvasView.isEditingText {
            canvasView.cancelTextFieldIfNeeded()
        } else {
            canvasView.onAction?(.cancel)
        }
    }
}

// MARK: - 工具栏状态模型

final class ScreenshotToolbarModel: ObservableObject {
    @Published var activeTool: ImageAnnotationTool = .none
    @Published var activeColorHex: UInt32 = ImageAnnotationColor.presets[0].hex
    @Published var strokeScale: CGFloat = 1.0
    @Published var canUndo: Bool = false
    @Published var canRedo: Bool = false
    /// 下一个将放置的序号（支持用户在工具条直接自定义起始值或增减）
    @Published var nextStepNumber: Int = 1
    /// 当前选中标注是否为序号（用于工具条直接显示并修改选中序号的值）
    @Published var selectedStepNumber: Int? = nil
    @Published var hasSelectedAnnotation: Bool = false
    @Published var selectedAnnotationSupportsColor: Bool = true

    var onToolChange: ((ImageAnnotationTool) -> Void)?
    var onColorChange: ((UInt32) -> Void)?
    var onStrokeChange: ((CGFloat) -> Void)?
    var onStepNumberAdjusted: ((Int) -> Void)?
    var onDeleteSelected: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onPin: (() -> Void)?
    var onSave: ((Bool) -> Void)?
    var onCopy: (() -> Void)?
    var onCancel: (() -> Void)?

    static let screenshotTools: [ImageAnnotationTool] = [
        .rectangle, .ellipse, .arrow, .freehand, .highlighter, .mosaic, .blur, .text, .step
    ]

    var showsSecondaryBar: Bool {
        activeTool != .none || hasSelectedAnnotation
    }

    var showsColorPicker: Bool {
        if hasSelectedAnnotation {
            return selectedAnnotationSupportsColor
        }
        return activeTool != .mosaic && activeTool != .blur && activeTool != .none
    }

    var activeToolHint: String {
        if selectedStepNumber != nil {
            return "拖拽手柄缩放/移箭头 · 双击徽章改序号 · ⌫ 删除"
        }
        if hasSelectedAnnotation {
            return "拖拽白点手柄缩放/改端点 · 拖边框移动 · ⌫ 删除"
        }
        switch activeTool {
        case .none: return ""
        case .step: return "单击放序号 · 拖拽拉出箭头 · 双击已有序号可修改"
        case .text: return "点击选区输入文字 · 双击已有文字可重新编辑"
        case .mosaic, .blur: return "拖拽框选要打码的区域 · 拖手柄可调整大小"
        case .arrow: return "拖拽拉出指示箭头 · 松手后可拖两端点调整"
        default: return "拖拽绘制 · 松手后可直接拖手柄缩放或边框移动"
        }
    }
}

// MARK: - 核心冻结画布（选区 + 窗口吸附 + 放大镜 + 就地标注）

final class ScreenshotOverlayCanvasView: NSView, NSTextFieldDelegate {
    private enum Phase {
        case idle
        case selecting
        case selected
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum DragMode {
        case none
        case newSelection(anchor: CGPoint)
        case moveSelection(lastPoint: CGPoint)
        case resizeSelection(handle: ResizeHandle, initialRect: CGRect, anchor: CGPoint)
        case moveAnnotation(id: UUID, lastImagePoint: CGPoint, snapshot: [ImageAnnotation], moved: Bool)
        case resizeAnnotation(id: UUID, handle: AnnotationEditHandle, initial: ImageAnnotation, snapshot: [ImageAnnotation], changed: Bool)
        case drawAnnotation(originImagePoint: CGPoint)
    }

    private enum InlineEditKind {
        case newText(imageOrigin: CGPoint)
        case editText(id: UUID)
        case editStepNumber(id: UUID)
    }

    let display: CapturedDisplay
    private let detectWindows: Bool
    private let showMagnifier: Bool

    private var phase: Phase = .idle
    private var dragMode: DragMode = .none
    private var selectionRect: CGRect = .zero
    private var hoveredWindowRect: CGRect?
    private var mouseLocationInView: CGPoint?
    private var isMouseInside = false

    // 标注数据（坐标采用整屏原图左上角像素坐标，调整选区不会破坏已有标注位置）
    private var annotations: [ImageAnnotation] = []
    private var draftAnnotation: ImageAnnotation?
    private var selectedAnnotationID: UUID?
    private var undoStack: [[ImageAnnotation]] = []
    private var redoStack: [[ImageAnnotation]] = []

    private var activeTextField: NSTextField?
    private var activeInlineEdit: InlineEditKind?

    private let toolbarModel = ScreenshotToolbarModel()
    private var toolbarHost: NSHostingView<ScreenshotFloatingToolbarView>?
    private var trackingArea: NSTrackingArea?

    /// 缓存转换到本视图局部 flipped 坐标的窗口矩形列表
    private let localWindowRects: [CGRect]

    var onAction: ((ScreenshotAction) -> Void)?
    var onHoverDisplay: (() -> Void)?
    var onBeginInteraction: (() -> Void)?

    var hasActiveSelection: Bool { phase != .idle }
    var isEditingText: Bool { activeTextField != nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var scaleX: CGFloat {
        guard bounds.width > 0 else { return display.backingScale }
        return CGFloat(display.image.width) / bounds.width
    }

    private var scaleY: CGFloat {
        guard bounds.height > 0 else { return display.backingScale }
        return CGFloat(display.image.height) / bounds.height
    }

    init(display: CapturedDisplay, detectWindows: Bool, showMagnifier: Bool) {
        self.display = display
        self.detectWindows = detectWindows
        self.showMagnifier = showMagnifier

        let sf = display.screenFrame
        let localBounds = CGRect(origin: .zero, size: sf.size)
        self.localWindowRects = display.windows.compactMap { win in
            let r = CGRect(
                x: win.frame.minX - sf.minX,
                y: sf.maxY - win.frame.maxY,
                width: win.frame.width,
                height: win.frame.height
            ).intersection(localBounds)
            return (r.width >= 24 && r.height >= 24) ? r : nil
        }

        super.init(frame: CGRect(origin: .zero, size: sf.size))
        wantsLayer = true
        setUpToolbar()
    }

    required init?(coder: NSCoder) { nil }

    private func setUpToolbar() {
        toolbarModel.onToolChange = { [weak self] _ in
            guard let self else { return }
            self.commitTextFieldIfNeeded()
            self.selectAnnotation(nil)
            self.updateToolbarLayout()
            // SwiftUI 对 @Published 变更异步重建二级栏，下一 RunLoop 再用真实 fittingSize 校准位置与尺寸
            DispatchQueue.main.async { [weak self] in
                self?.updateToolbarLayout()
            }
            self.updateCursor(at: self.mouseLocationInView)
            self.needsDisplay = true
        }
        toolbarModel.onColorChange = { [weak self] newColor in
            guard let self else { return }
            if let field = self.activeTextField {
                let sample = ImageAnnotation(kind: .text(origin: .zero, text: "", fontSize: 16),
                                             colorHex: newColor)
                field.textColor = sample.nsColor
                field.backgroundColor = sample.isLightColor
                    ? NSColor.black.withAlphaComponent(0.76)
                    : NSColor.white.withAlphaComponent(0.90)
            }
            if let sel = self.selectedAnnotationID,
               let idx = self.annotations.firstIndex(where: { $0.id == sel }),
               self.annotations[idx].supportsColor,
               self.annotations[idx].colorHex != newColor {
                self.pushUndoSnapshot()
                self.annotations[idx].colorHex = newColor
                self.redoStack.removeAll()
                self.syncUndoState()
                self.needsDisplay = true
            }
        }
        toolbarModel.onStrokeChange = { [weak self] _ in
            guard let self else { return }
            if let sel = self.selectedAnnotationID,
               let idx = self.annotations.firstIndex(where: { $0.id == sel }) {
                var updated = self.annotations[idx]
                updated.applyStrokeScale(
                    lineWidth: self.activeLineWidth(),
                    fontSize: self.activeFontSize(),
                    stepRadius: self.activeStepRadius(),
                    mosaicBlock: 8.0 * self.display.backingScale * self.toolbarModel.strokeScale,
                    blurRadius: 9.0 * self.display.backingScale * self.toolbarModel.strokeScale
                )
                if updated != self.annotations[idx] {
                    self.pushUndoSnapshot()
                    self.annotations[idx] = updated
                    self.redoStack.removeAll()
                    self.syncUndoState()
                }
            }
            self.needsDisplay = true
        }
        toolbarModel.onStepNumberAdjusted = { [weak self] newVal in
            guard let self else { return }
            self.cancelTextFieldIfNeeded()
            let clamped = max(0, min(999, newVal))
            if let sel = self.selectedAnnotationID,
               let idx = self.annotations.firstIndex(where: { $0.id == sel }),
               case .step(_, _, let oldNum, _) = self.annotations[idx].kind {
                guard oldNum != clamped else { return }
                self.pushUndoSnapshot()
                self.annotations[idx].updateStepNumber(clamped)
                self.toolbarModel.selectedStepNumber = clamped
                self.toolbarModel.nextStepNumber = min(999, clamped + 1)
                self.redoStack.removeAll()
                self.syncUndoState()
                self.needsDisplay = true
            } else {
                self.toolbarModel.nextStepNumber = clamped
            }
        }
        toolbarModel.onDeleteSelected = { [weak self] in
            self?.deleteSelectedAnnotation()
        }
        toolbarModel.onUndo = { [weak self] in self?.performUndo() }
        toolbarModel.onRedo = { [weak self] in self?.performRedo() }
        toolbarModel.onPin = { [weak self] in self?.emitSelectionAction { .pin($0) } }
        toolbarModel.onSave = { [weak self] shiftHeld in
            self?.emitSelectionAction { .save($0, showSavePanel: shiftHeld) }
        }
        toolbarModel.onCopy = { [weak self] in self?.emitSelectionAction { .copy($0) } }
        toolbarModel.onCancel = { [weak self] in self?.onAction?(.cancel) }

        let host = NSHostingView(rootView: ScreenshotFloatingToolbarView(model: toolbarModel))
        host.isHidden = true
        addSubview(host)
        toolbarHost = host
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func clearHoverOnly() {
        isMouseInside = false
        mouseLocationInView = nil
        hoveredWindowRect = nil
        needsDisplay = true
    }

    func clearInactiveDisplayState() {
        if phase == .idle {
            isMouseInside = false
            mouseLocationInView = nil
            hoveredWindowRect = nil
            needsDisplay = true
        } else {
            cancelTextFieldIfNeeded()
            phase = .idle
            dragMode = .none
            selectionRect = .zero
            annotations.removeAll()
            draftAnnotation = nil
            selectAnnotation(nil)
            toolbarModel.nextStepNumber = 1
            undoStack.removeAll()
            redoStack.removeAll()
            syncUndoState()
            toolbarHost?.isHidden = true
            isMouseInside = false
            mouseLocationInView = nil
            hoveredWindowRect = nil
            needsDisplay = true
        }
    }

    // MARK: - 坐标换算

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
            DispatchQueue.main.async { [weak self] in
                self?.updateToolbarLayout()
            }
        }
    }

    private func deleteSelectedAnnotation() {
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

    private func viewToImage(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x * scaleX, y: pt.y * scaleY)
    }

    private func imageToView(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x / scaleX, y: pt.y / scaleY)
    }

    private func clampToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, pt.x), bounds.width),
                y: min(max(0, pt.y), bounds.height))
    }

    private func clampedSelection(_ rect: CGRect) -> CGRect {
        rect.standardized.intersection(bounds)
    }

    private func activeLineWidth() -> CGFloat {
        2.6 * display.backingScale * toolbarModel.strokeScale
    }

    private func activeFontSize() -> CGFloat {
        15.0 * display.backingScale * toolbarModel.strokeScale
    }

    private func activeStepRadius() -> CGFloat {
        11.5 * display.backingScale * toolbarModel.strokeScale
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. 原始冻结屏幕画面（flipped 视图中局部翻转绘制 CGImage）
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(display.image, in: bounds)
        ctx.restoreGState()

        // 2. 暗色遮罩（选区内部镂空，呈现明亮原图）
        let highlightRect: CGRect? = {
            if phase == .selecting || phase == .selected {
                return selectionRect.isEmpty ? nil : selectionRect
            }
            return detectWindows ? hoveredWindowRect : nil
        }()

        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36))
        if let hole = highlightRect {
            let maskPath = CGMutablePath()
            maskPath.addRect(bounds)
            maskPath.addRect(hole)
            ctx.addPath(maskPath)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 3. 选区内的实时矢量标注（与原图等比例对齐）
        if (phase == .selected || phase == .selecting), !selectionRect.isEmpty {
            let all = draftAnnotation.map { annotations + [$0] } ?? annotations
            if !all.isEmpty {
                ctx.saveGState()
                ctx.clip(to: selectionRect)
                ctx.scaleBy(x: 1.0 / scaleX, y: 1.0 / scaleY)
                ImageAnnotationRenderer.draw(
                    annotations: all,
                    selectedID: selectedAnnotationID,
                    handlePixelScale: scaleX,
                    in: ctx,
                    imageSize: CGSize(width: display.image.width, height: display.image.height),
                    sourceImage: display.image
                )
                ctx.restoreGState()
            }
        }

        // 4. 选区边框 / 窗口吸附高亮 / 8 个缩放手柄 / 尺寸标签
        if let hole = highlightRect {
            drawSelectionChrome(hole, isWindowPreview: phase == .idle, in: ctx)
        }

        // 5. 空闲态十字准星 + 像素放大镜（框选前和框选中显示，已选定并标注时隐藏不遮挡画面）
        if isMouseInside, let cursor = mouseLocationInView {
            if phase == .idle {
                drawCrosshair(at: cursor, in: ctx)
            }
            if showMagnifier && (phase == .idle || phase == .selecting) {
                drawMagnifier(at: cursor, in: ctx)
            }
        }
    }

    private func drawSelectionChrome(_ rect: CGRect, isWindowPreview: Bool, in ctx: CGContext) {
        ctx.saveGState()
        let borderColor = isWindowPreview
            ? CGColor(srgbRed: 0.20, green: 0.62, blue: 1.0, alpha: 0.92)
            : CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
        ctx.setStrokeColor(borderColor)
        ctx.setLineWidth(isWindowPreview ? 2.2 : 1.6)
        ctx.stroke(rect.insetBy(dx: -0.5, dy: -0.5))

        // 内部 0.5pt 白色高光边，保证深色背景下选区轮廓清晰
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.72))
        ctx.setLineWidth(0.75)
        ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()

        // 8 个调节手柄（仅在已选定且未进入标注工具时展示，避免干扰画图）
        if phase == .selected && toolbarModel.activeTool == .none {
            for handle in ResizeHandle.allCases {
                let c = handleCenter(handle, for: rect)
                let dot = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
                ctx.saveGState()
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fillEllipse(in: dot)
                ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1))
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: dot)
                ctx.restoreGState()
            }
        }

        // 左上角尺寸胶囊（显示真实像素尺寸 W × H）
        let pxW = max(1, Int((rect.width * scaleX).rounded()))
        let pxH = max(1, Int((rect.height * scaleY).rounded()))
        let badgeText = isWindowPreview ? "单击选中窗口 · \(pxW) × \(pxH)" : "\(pxW) × \(pxH)"
        drawPillLabel(badgeText, above: rect, in: ctx)
    }

    private func drawPillLabel(_ text: String, above rect: CGRect, in ctx: CGContext) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let nsStr = text as NSString
        let size = nsStr.size(withAttributes: attrs)
        let padX: CGFloat = 8
        let padY: CGFloat = 3.5
        let pillW = size.width + padX * 2
        let pillH = size.height + padY * 2

        var x = rect.minX
        var y = rect.minY - pillH - 6
        if y < 6 { y = rect.minY + 6 }
        if x + pillW > bounds.width - 6 { x = max(6, bounds.width - pillW - 6) }

        let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.80))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18))
        ctx.setLineWidth(0.7)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        nsStr.draw(at: CGPoint(x: x + padX, y: y + padY), withAttributes: attrs)
    }

    private func drawCrosshair(at point: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.48))
        ctx.setLineWidth(0.8)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.move(to: CGPoint(x: 0, y: point.y))
        ctx.addLine(to: CGPoint(x: bounds.width, y: point.y))
        ctx.move(to: CGPoint(x: point.x, y: 0))
        ctx.addLine(to: CGPoint(x: point.x, y: bounds.height))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawMagnifier(at cursor: CGPoint, in ctx: CGContext) {
        let gridCells = 11 // 11 × 11 像素网格（中心 1 格为当前像素）
        let cellSize: CGFloat = 11
        let gridSide = CGFloat(gridCells) * cellSize
        let infoH: CGFloat = 42
        let boxW = gridSide
        let boxH = gridSide + infoH

        // 自动避让屏幕边界
        var bx = cursor.x + 20
        var by = cursor.y + 20
        if bx + boxW > bounds.width - 10 { bx = cursor.x - boxW - 20 }
        if by + boxH > bounds.height - 10 { by = cursor.y - boxH - 20 }
        bx = max(8, min(bx, bounds.width - boxW - 8))
        by = max(8, min(by, bounds.height - boxH - 8))

        let boxRect = CGRect(x: bx, y: by, width: boxW, height: boxH)
        let gridRect = CGRect(x: bx, y: by, width: gridSide, height: gridSide)
        let infoRect = CGRect(x: bx, y: by + gridSide, width: gridSide, height: infoH)

        let px = max(0, min(display.image.width - 1, Int((cursor.x * scaleX).rounded())))
        let py = max(0, min(display.image.height - 1, Int((cursor.y * scaleY).rounded())))
        let half = gridCells / 2

        let cardPath = CGPath(roundedRect: boxRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 16,
                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38))
        ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 0.92))
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        // 放大像素区域（关闭插值以呈现清晰像素块）
        let srcRect = CGRect(x: px - half, y: py - half, width: gridCells, height: gridCells)
        let validSrc = srcRect.intersection(CGRect(x: 0, y: 0, width: display.image.width, height: display.image.height))
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1))
        ctx.fill(gridRect)

        if !validSrc.isEmpty, let patch = display.image.cropping(to: validSrc) {
            let dstX = gridRect.minX + (validSrc.minX - srcRect.minX) * cellSize
            let dstY = gridRect.minY + (validSrc.minY - srcRect.minY) * cellSize
            let dstRect = CGRect(x: dstX, y: dstY, width: validSrc.width * cellSize, height: validSrc.height * cellSize)
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.translateBy(x: 0, y: dstRect.minY + dstRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(patch, in: dstRect)
            ctx.restoreGState()
        }

        // 细网格线
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10))
        ctx.setLineWidth(0.5)
        for i in 1..<gridCells {
            let offset = CGFloat(i) * cellSize
            ctx.move(to: CGPoint(x: gridRect.minX + offset, y: gridRect.minY))
            ctx.addLine(to: CGPoint(x: gridRect.minX + offset, y: gridRect.maxY))
            ctx.move(to: CGPoint(x: gridRect.minX, y: gridRect.minY + offset))
            ctx.addLine(to: CGPoint(x: gridRect.maxX, y: gridRect.minY + offset))
        }
        ctx.strokePath()

        // 中心 1px 十字高亮格
        let centerCell = CGRect(x: gridRect.minX + CGFloat(half) * cellSize,
                                y: gridRect.minY + CGFloat(half) * cellSize,
                                width: cellSize, height: cellSize)
        ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.62, blue: 1.0, alpha: 1))
        ctx.setLineWidth(1.5)
        ctx.stroke(centerCell)

        // 底部信息条（坐标/尺寸 + 色值 HEX + 按 C 复制）
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.94))
        ctx.fill(infoRect)

        let rgb = display.samplePixelRGB(x: px, y: py) ?? (0, 0, 0)
        let hex = String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)

        // 色块小圆点
        let swatch = CGRect(x: infoRect.minX + 8, y: infoRect.minY + 23, width: 10, height: 10)
        ctx.setFillColor(CGColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255,
                                 blue: CGFloat(rgb.b) / 255, alpha: 1))
        ctx.fillEllipse(in: swatch)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5))
        ctx.setLineWidth(0.7)
        ctx.strokeEllipse(in: swatch)

        let topLine: String
        if phase == .selecting && !selectionRect.isEmpty {
            let sw = max(1, Int((selectionRect.width * scaleX).rounded()))
            let sh = max(1, Int((selectionRect.height * scaleY).rounded()))
            topLine = "\(sw) × \(sh) px"
        } else {
            topLine = "(\(px), \(py))"
        }

        let topAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.72),
        ]
        let hexAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.55),
        ]
        (topLine as NSString).draw(at: CGPoint(x: infoRect.minX + 8, y: infoRect.minY + 5), withAttributes: topAttrs)
        (hex as NSString).draw(at: CGPoint(x: infoRect.minX + 22, y: infoRect.minY + 21), withAttributes: hexAttrs)
        ("C" as NSString).draw(at: CGPoint(x: infoRect.maxX - 16, y: infoRect.minY + 22), withAttributes: hintAttrs)

        ctx.restoreGState()

        // 外框细描边
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24))
        ctx.setLineWidth(0.9)
        ctx.addPath(cardPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - 8 手柄几何与命中检测

    private func handleCenter(_ handle: ResizeHandle, for r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitTestHandle(at point: CGPoint) -> ResizeHandle? {
        guard phase == .selected && toolbarModel.activeTool == .none else { return nil }
        for handle in ResizeHandle.allCases {
            let c = handleCenter(handle, for: selectionRect)
            if abs(point.x - c.x) <= 8 && abs(point.y - c.y) <= 8 {
                return handle
            }
        }
        return nil
    }

    private func updateHoveredWindow(at point: CGPoint) {
        guard phase == .idle, detectWindows else {
            hoveredWindowRect = nil
            return
        }
        hoveredWindowRect = localWindowRects.first(where: { $0.contains(point) })
    }

    private func updateCursor(at point: CGPoint?) {
        guard let point else {
            NSCursor.crosshair.set()
            return
        }
        if let toolbarHost, !toolbarHost.isHidden, toolbarHost.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        if phase == .selected {
            // 若悬停在当前选中标注的控制手柄上，优先给出缩放/调整光标
            if let sel = selectedAnnotationID,
               let item = annotations.first(where: { $0.id == sel }),
               let aHandle = item.hitTestHandle(at: viewToImage(point), tolerance: 9 * scaleX) {
                switch aHandle {
                case .left, .right: NSCursor.resizeLeftRight.set()
                case .top, .bottom: NSCursor.resizeUpDown.set()
                default: NSCursor.crosshair.set()
                }
                return
            }
            if toolbarModel.activeTool == .text {
                NSCursor.iBeam.set()
                return
            }
            if toolbarModel.activeTool != .none {
                let imgPt = viewToImage(point)
                if annotations.contains(where: { $0.hitTestBody(at: imgPt, tolerance: 7 * scaleX, hollowInterior: true) }) {
                    NSCursor.openHand.set()
                } else {
                    NSCursor.crosshair.set()
                }
                return
            }
            if let handle = hitTestHandle(at: point) {
                switch handle {
                case .left, .right: NSCursor.resizeLeftRight.set()
                case .top, .bottom: NSCursor.resizeUpDown.set()
                default: NSCursor.crosshair.set()
                }
                return
            }
            if selectionRect.contains(point) {
                NSCursor.openHand.set()
                return
            }
        }
        NSCursor.crosshair.set()
    }

    // MARK: - 悬浮工具栏布局

    private func updateToolbarLayout() {
        guard let host = toolbarHost else { return }
        guard phase == .selected, !selectionRect.isEmpty else {
            host.isHidden = true
            return
        }
        host.isHidden = false
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let margin: CGFloat = 10

        var x = selectionRect.maxX - size.width
        if x < margin { x = selectionRect.minX }
        x = max(margin, min(x, bounds.width - size.width - margin))

        var y = selectionRect.maxY + 10
        if y + size.height > bounds.height - margin {
            // 底部空间不够，翻到选区上方
            y = selectionRect.minY - size.height - 10
        }
        if y < margin {
            // 几乎全屏选区时，内嵌到底部偏上位置
            y = max(margin, selectionRect.maxY - size.height - 14)
        }
        host.frame = CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    // MARK: - 鼠标事件

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocationInView = pt
        if phase == .idle {
            onHoverDisplay?()
            updateHoveredWindow(at: pt)
        }
        updateCursor(at: pt)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        if phase == .idle {
            hoveredWindowRect = nil
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocationInView = pt
        if phase == .idle {
            updateHoveredWindow(at: pt)
        }
        updateCursor(at: pt)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        if let toolbarHost, !toolbarHost.isHidden, toolbarHost.frame.contains(pt) {
            return
        }
        if activeTextField != nil {
            cancelTextFieldIfNeeded()
            return
        }
        if phase == .selected && toolbarModel.activeTool != .none {
            toolbarModel.activeTool = .none
            toolbarModel.onToolChange?(.none)
            return
        }
        onAction?(.cancel)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        // 点击悬浮工具条空白/分隔线/文字提示区域时直接吸收，绝不穿透成“选区外重框清空标注”
        if let toolbarHost, !toolbarHost.isHidden, toolbarHost.frame.contains(pt) {
            return
        }

        commitTextFieldIfNeeded()
        onBeginInteraction?()
        window?.makeFirstResponder(self)

        mouseLocationInView = pt

        // 1. 空闲态：准备框选或单击吸附窗口
        if phase == .idle {
            dragMode = .newSelection(anchor: pt)
            phase = .selecting
            selectionRect = CGRect(origin: pt, size: .zero)
            toolbarHost?.isHidden = true
            needsDisplay = true
            return
        }

        // 2. 已选定态
        guard phase == .selected else { return }

        // 2a. 正在使用标注工具（先支持直接拖动手柄缩放 / 双击改序号文字 / 拖边框移动已有标注，无需频繁切工具）
        if toolbarModel.activeTool != .none {
            let imgPt = viewToImage(pt)

            // 1) 优先命中当前选中标注的编辑手柄（允许手柄略微伸出选区边界也能抓到）
            if let sel = selectedAnnotationID,
               let item = annotations.first(where: { $0.id == sel }),
               let aHandle = item.hitTestHandle(at: imgPt, tolerance: 10 * scaleX) {
                dragMode = .resizeAnnotation(id: item.id, handle: aHandle, initial: item, snapshot: annotations, changed: false)
                needsDisplay = true
                return
            }

            guard selectionRect.contains(pt) else { return }

            // 2) 双击已有序号或文字标注（限定 .step/.text，避免被后画的空心框遮挡）→ 就地弹出编辑框修改数字/文本
            if event.clickCount == 2,
               let hit = annotations.last(where: { item in
                   switch item.kind {
                   case .step, .text:
                       return item.hitTestBody(at: imgPt, tolerance: 8 * scaleX, hollowInterior: false)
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

            // 3) 单击已有标注的边框/主体（空心框仅命中边框，确保仍可在大框内部画小框）→ 选中并直接拖动移动
            if let hit = annotations.last(where: { $0.hitTestBody(at: imgPt, tolerance: 7 * scaleX, hollowInterior: true) }) {
                selectAnnotation(hit.id)
                dragMode = .moveAnnotation(id: hit.id, lastImagePoint: imgPt, snapshot: annotations, moved: false)
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }

            // 4) 空白处开始绘制新标注
            selectAnnotation(nil)
            if toolbarModel.activeTool == .text {
                beginTextInput(atViewPoint: pt, imageOrigin: imgPt)
                return
            }

            let lw = activeLineWidth()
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
                let block = 8.0 * display.backingScale * toolbarModel.strokeScale
                draftAnnotation = ImageAnnotation(kind: .mosaic(rect: CGRect(origin: imgPt, size: .zero), blockSize: block),
                                                  colorHex: toolbarModel.activeColorHex, lineWidth: lw)
            case .blur:
                let radius = 9.0 * display.backingScale * toolbarModel.strokeScale
                draftAnnotation = ImageAnnotation(kind: .blur(rect: CGRect(origin: imgPt, size: .zero), radius: radius),
                                                  colorHex: toolbarModel.activeColorHex, lineWidth: lw)
            case .step:
                let radius = activeStepRadius()
                let nextNum = toolbarModel.nextStepNumber
                draftAnnotation = ImageAnnotation(kind: .step(center: imgPt, pointer: nil, number: nextNum, radius: radius),
                                                  colorHex: toolbarModel.activeColorHex, lineWidth: lw)
            case .none, .text:
                break
            }
            dragMode = .drawAnnotation(originImagePoint: imgPt)
            needsDisplay = true
            return
        }

        // 2b. 选择/调选区态：优先命中选中标注手柄 → 选区 8 手柄 → 双击改序号/文字或复制 → 命中标注移动 → 拖动选区 → 外部重框
        let imgPt = viewToImage(pt)
        if let sel = selectedAnnotationID,
           let item = annotations.first(where: { $0.id == sel }),
           let aHandle = item.hitTestHandle(at: imgPt, tolerance: 10 * scaleX) {
            dragMode = .resizeAnnotation(id: item.id, handle: aHandle, initial: item, snapshot: annotations, changed: false)
            needsDisplay = true
            return
        }

        if let handle = hitTestHandle(at: pt) {
            selectAnnotation(nil)
            dragMode = .resizeSelection(handle: handle, initialRect: selectionRect, anchor: pt)
            toolbarHost?.isHidden = true
            return
        }

        if selectionRect.contains(pt) {
            // 双击优先命中可就地编辑的序号/文字（即使外围画有空心矩形框）
            if event.clickCount == 2,
               let editHit = annotations.last(where: { item in
                   switch item.kind {
                   case .step, .text:
                       return item.hitTestBody(at: imgPt, tolerance: 8 * scaleX, hollowInterior: false)
                   default:
                       return false
                   }
               }) {
                if case .step(let center, _, let number, _) = editHit.kind {
                    selectAnnotation(editHit.id)
                    beginStepNumberInput(for: editHit.id, currentNumber: number, atViewPoint: imageToView(center))
                    return
                }
                if case .text(_, let text, let fontSize) = editHit.kind {
                    selectAnnotation(editHit.id)
                    let box = editHit.boundingBox
                    beginEditExistingText(for: editHit.id, currentText: text, fontSize: fontSize,
                                          centeredAtViewPoint: imageToView(CGPoint(x: box.midX, y: box.midY)))
                    return
                }
            }
            if let hit = annotations.last(where: { $0.hitTestBody(at: imgPt, tolerance: 8 * scaleX, hollowInterior: true) }) {
                selectAnnotation(hit.id)
                dragMode = .moveAnnotation(id: hit.id, lastImagePoint: imgPt, snapshot: annotations, moved: false)
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }
            if event.clickCount == 2 {
                emitSelectionAction { .copy($0) }
                return
            }
            selectAnnotation(nil)
            dragMode = .moveSelection(lastPoint: pt)
            NSCursor.closedHand.set()
            toolbarHost?.isHidden = true
            needsDisplay = true
            return
        }

        // 在选区外点击拖拽 → 开启全新选区（清空旧标注）
        annotations.removeAll()
        draftAnnotation = nil
        selectAnnotation(nil)
        toolbarModel.nextStepNumber = 1
        undoStack.removeAll()
        redoStack.removeAll()
        syncUndoState()
        dragMode = .newSelection(anchor: pt)
        phase = .selecting
        selectionRect = CGRect(origin: pt, size: .zero)
        toolbarHost?.isHidden = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mouseLocationInView = pt

        switch dragMode {
        case .none:
            return

        case .newSelection(let anchor):
            var dx = pt.x - anchor.x
            var dy = pt.y - anchor.y
            if event.modifierFlags.contains(.shift) {
                let side = max(abs(dx), abs(dy))
                dx = dx >= 0 ? side : -side
                dy = dy >= 0 ? side : -side
            }
            selectionRect = clampedSelection(CGRect(x: anchor.x, y: anchor.y, width: dx, height: dy))
            needsDisplay = true

        case .moveSelection(let lastPoint):
            var dx = pt.x - lastPoint.x
            var dy = pt.y - lastPoint.y
            if selectionRect.minX + dx < 0 { dx = -selectionRect.minX }
            if selectionRect.maxX + dx > bounds.width { dx = bounds.width - selectionRect.maxX }
            if selectionRect.minY + dy < 0 { dy = -selectionRect.minY }
            if selectionRect.maxY + dy > bounds.height { dy = bounds.height - selectionRect.maxY }
            selectionRect = selectionRect.offsetBy(dx: dx, dy: dy)
            dragMode = .moveSelection(lastPoint: pt)
            needsDisplay = true

        case .resizeSelection(let handle, let initial, let anchor):
            let dx = pt.x - anchor.x
            let dy = pt.y - anchor.y
            var minX = initial.minX, maxX = initial.maxX
            var minY = initial.minY, maxY = initial.maxY
            switch handle {
            case .topLeft:     minX += dx; minY += dy
            case .top:         minY += dy
            case .topRight:    maxX += dx; minY += dy
            case .right:       maxX += dx
            case .bottomRight: maxX += dx; maxY += dy
            case .bottom:      maxY += dy
            case .bottomLeft:  minX += dx; maxY += dy
            case .left:        minX += dx
            }
            let next = CGRect(x: min(minX, maxX), y: min(minY, maxY),
                              width: max(8, abs(maxX - minX)), height: max(8, abs(maxY - minY)))
            selectionRect = clampedSelection(next)
            needsDisplay = true

        case .moveAnnotation(let id, let lastImgPt, let snapshot, _):
            let imgPt = viewToImage(pt)
            if let idx = annotations.firstIndex(where: { $0.id == id }) {
                annotations[idx].translate(dx: imgPt.x - lastImgPt.x, dy: imgPt.y - lastImgPt.y)
                dragMode = .moveAnnotation(id: id, lastImagePoint: imgPt, snapshot: snapshot, moved: true)
                needsDisplay = true
            }

        case .resizeAnnotation(let id, let handle, let initial, let snapshot, _):
            let clampedPt = CGPoint(
                x: min(max(selectionRect.minX, pt.x), selectionRect.maxX),
                y: min(max(selectionRect.minY, pt.y), selectionRect.maxY)
            )
            let imgPt = viewToImage(clampedPt)
            if let idx = annotations.firstIndex(where: { $0.id == id }) {
                annotations[idx].applyHandleDrag(handle, to: imgPt, initial: initial, shiftHeld: event.modifierFlags.contains(.shift))
                dragMode = .resizeAnnotation(id: id, handle: handle, initial: initial, snapshot: snapshot, changed: true)
                needsDisplay = true
            }

        case .drawAnnotation(let originImgPt):
            guard var current = draftAnnotation else { return }
            let clampedPt = CGPoint(
                x: min(max(selectionRect.minX, pt.x), selectionRect.maxX),
                y: min(max(selectionRect.minY, pt.y), selectionRect.maxY)
            )
            let imgPt = viewToImage(clampedPt)
            let rect = CGRect(
                x: min(originImgPt.x, imgPt.x),
                y: min(originImgPt.y, imgPt.y),
                width: abs(imgPt.x - originImgPt.x),
                height: abs(imgPt.y - originImgPt.y)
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
    }

    override func mouseUp(with event: NSEvent) {
        let mode = dragMode
        dragMode = .none

        switch mode {
        case .none:
            break

        case .newSelection:
            if selectionRect.width < 6 || selectionRect.height < 6 {
                // 单击未拖拽：如果悬停在识别到的窗口上，直接选中该窗口
                if detectWindows, let winRect = hoveredWindowRect, winRect.width >= 12, winRect.height >= 12 {
                    selectionRect = winRect
                    phase = .selected
                    updateToolbarLayout()
                } else {
                    selectionRect = .zero
                    phase = .idle
                }
            } else {
                phase = .selected
                updateToolbarLayout()
            }
            needsDisplay = true

        case .moveSelection, .resizeSelection:
            updateToolbarLayout()
            updateCursor(at: mouseLocationInView)
            needsDisplay = true

        case .moveAnnotation(_, _, let snapshot, let moved):
            if moved {
                undoStack.append(snapshot)
                if undoStack.count > 50 { undoStack.removeFirst() }
                redoStack.removeAll()
                syncUndoState()
            }
            updateCursor(at: mouseLocationInView)
            needsDisplay = true

        case .resizeAnnotation(_, _, _, let snapshot, let changed):
            if changed {
                undoStack.append(snapshot)
                if undoStack.count > 50 { undoStack.removeFirst() }
                redoStack.removeAll()
                syncUndoState()
            }
            updateCursor(at: mouseLocationInView)
            needsDisplay = true

        case .drawAnnotation:
            guard let finished = draftAnnotation else { return }
            draftAnnotation = nil
            if isMeaningful(finished) {
                pushUndoSnapshot()
                annotations.append(finished)
                // 画完松手后自动选中，用户可立即拖拽手柄缩放或拖动边框微调，无需撤销重画
                selectAnnotation(finished.id)
                if case .step(_, _, let placedNum, _) = finished.kind {
                    toolbarModel.nextStepNumber = min(999, placedNum + 1)
                }
                redoStack.removeAll()
                syncUndoState()
            }
            needsDisplay = true
        }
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

    // MARK: - 键盘快捷键

    override func keyDown(with event: NSEvent) {
        if handleKeyEvent(event) { return }
        super.keyDown(with: event)
    }

    /// 供 `keyDown` 与 `performKeyEquivalent` 共用的统一按键处理器（兼容非拉丁键盘布局 keyCode 兜底）。
    @discardableResult
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = event.keyCode

        // Esc：正在输文字则取消文字，否则立即退出截图
        if code == 53 {
            if activeTextField != nil {
                cancelTextFieldIfNeeded()
            } else {
                onAction?(.cancel)
            }
            return true
        }

        // ↩ / 小键盘 Enter：复制并完成
        if code == 36 || code == 76 {
            if phase == .selected {
                emitSelectionAction { .copy($0) }
                return true
            }
            return false
        }

        // ⌘A：全选当前显示器
        if flags == .command && (chars == "a" || code == 0) {
            selectionRect = bounds
            phase = .selected
            updateToolbarLayout()
            needsDisplay = true
            return true
        }

        // ⌘Z / ⇧⌘Z：撤销与重做
        if flags == .command && (chars == "z" || code == 6) {
            performUndo()
            return true
        }
        if flags == [.command, .shift] && (chars == "z" || code == 6) {
            performRedo()
            return true
        }

        // ⌘C：复制并完成
        if flags == .command && (chars == "c" || code == 8) && phase == .selected {
            emitSelectionAction { .copy($0) }
            return true
        }

        // ⌘S / ⇧⌘S：静默保存 / 另存为
        if (flags == .command || flags == [.command, .shift]) && (chars == "s" || code == 1) && phase == .selected {
            emitSelectionAction { .save($0, showSavePanel: flags.contains(.shift)) }
            return true
        }

        // ⌫ / ⌦：删除选中的标注
        if (code == 51 || code == 117), selectedAnnotationID != nil {
            deleteSelectedAnnotation()
            return true
        }

        // 放大镜状态下按 C：复制当前像素 HEX 色值并退出
        if flags.isEmpty && (chars == "c" || code == 8) && (phase == .idle || phase == .selecting),
           let pt = mouseLocationInView {
            let px = max(0, min(display.image.width - 1, Int((pt.x * scaleX).rounded())))
            let py = max(0, min(display.image.height - 1, Int((pt.y * scaleY).rounded())))
            if let rgb = display.samplePixelRGB(x: px, y: py) {
                let hex = String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
                onAction?(.copyColor(hex))
                return true
            }
        }

        // 已选定态按 P：钉住悬浮
        if flags.isEmpty && (chars == "p" || code == 35) && phase == .selected {
            emitSelectionAction { .pin($0) }
            return true
        }

        // 方向键微调选区位置（1pt，按住 Shift 10pt）
        if phase == .selected && toolbarModel.activeTool == .none {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            var dx: CGFloat = 0, dy: CGFloat = 0
            switch code {
            case 123: dx = -step
            case 124: dx = step
            case 125: dy = step
            case 126: dy = -step
            default: break
            }
            if dx != 0 || dy != 0 {
                var r = selectionRect.offsetBy(dx: dx, dy: dy)
                r.origin.x = max(0, min(r.origin.x, bounds.width - r.width))
                r.origin.y = max(0, min(r.origin.y, bounds.height - r.height))
                selectionRect = r
                updateToolbarLayout()
                needsDisplay = true
                return true
            }
        }

        return false
    }

    // MARK: - 撤销与重做

    private func pushUndoSnapshot() {
        undoStack.append(annotations)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    private func performUndo() {
        cancelTextFieldIfNeeded()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = prev
        selectAnnotation(nil)
        toolbarModel.nextStepNumber = ImageAnnotation.nextStepNumber(in: annotations)
        syncUndoState()
        needsDisplay = true
    }

    private func performRedo() {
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
        let screenFontSize = min(max(13, activeFontSize() / scaleY), 32)
        let fieldW: CGFloat = min(260, max(150, selectionRect.width - 16))
        let fieldH: CGFloat = screenFontSize * 1.55 + 8
        let x = min(max(selectionRect.minX + 4, viewPoint.x), max(selectionRect.minX + 4, bounds.width - fieldW - 8))
        let y = min(max(selectionRect.minY + 4, viewPoint.y), max(selectionRect.minY + 4, bounds.height - fieldH - 8))

        let sample = ImageAnnotation(kind: .text(origin: imageOrigin, text: "", fontSize: activeFontSize()),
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
        field.placeholderString = "输入文字，↩ 确认 / Esc 取消"
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        activeTextField = field
        activeInlineEdit = .newText(imageOrigin: viewToImage(CGPoint(x: x + 4, y: y + 4)))
    }

    private func beginEditExistingText(for id: UUID, currentText: String, fontSize imgFontSize: CGFloat, centeredAtViewPoint centerPoint: CGPoint) {
        commitTextFieldIfNeeded()
        let screenFontSize = min(max(13, imgFontSize / scaleY), 32)
        let fieldW: CGFloat = min(260, max(150, selectionRect.width - 16))
        let fieldH: CGFloat = screenFontSize * 1.55 + 8
        let x = min(max(selectionRect.minX + 4, centerPoint.x - fieldW * 0.5), max(selectionRect.minX + 4, bounds.width - fieldW - 8))
        let y = min(max(selectionRect.minY + 4, centerPoint.y - fieldH * 0.5), max(selectionRect.minY + 4, bounds.height - fieldH - 8))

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
        let fieldW: CGFloat = 62
        let fieldH: CGFloat = 28
        let x = min(max(6, viewPoint.x - fieldW * 0.5), max(6, bounds.width - fieldW - 6))
        let y = min(max(6, viewPoint.y - fieldH * 0.5), max(6, bounds.height - fieldH - 6))

        let field = NSTextField(frame: CGRect(x: x, y: y, width: fieldW, height: fieldH))
        field.stringValue = "\(currentNumber)"
        field.alignment = .center
        field.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        field.drawsBackground = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.placeholderString = "序号"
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
            let item = ImageAnnotation(
                kind: .text(origin: imageOrigin, text: raw, fontSize: activeFontSize()),
                colorHex: toolbarModel.activeColorHex,
                lineWidth: activeLineWidth()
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

    // MARK: - 选区裁剪与动作派发

    private func emitSelectionAction(_ builder: (ScreenshotSelectionOutput) -> ScreenshotAction) {
        commitTextFieldIfNeeded()
        guard phase == .selected, selectionRect.width >= 2, selectionRect.height >= 2 else { return }

        let px = max(0, min(display.image.width - 1, Int((selectionRect.minX * scaleX).rounded())))
        let py = max(0, min(display.image.height - 1, Int((selectionRect.minY * scaleY).rounded())))
        let pw = max(1, min(display.image.width - px, Int((selectionRect.width * scaleX).rounded())))
        let ph = max(1, min(display.image.height - py, Int((selectionRect.height * scaleY).rounded())))
        let cropPixelRect = CGRect(x: px, y: py, width: pw, height: ph)

        guard let cropped = display.image.cropping(to: cropPixelRect) else {
            onAction?(.cancel)
            return
        }

        // 将所有标注平移到裁剪图的局部像素坐标系
        let translated: [ImageAnnotation] = annotations.map { item in
            var copy = item
            copy.translate(dx: -CGFloat(px), dy: -CGFloat(py))
            return copy
        }

        // 转换选区到 AppKit 全局屏幕坐标（左下角原点），供贴图原地悬浮
        let sf = display.screenFrame
        let globalRect = CGRect(
            x: sf.minX + selectionRect.minX,
            y: sf.maxY - selectionRect.maxY,
            width: selectionRect.width,
            height: selectionRect.height
        )

        let output = ScreenshotSelectionOutput(
            croppedBaseImage: cropped,
            annotations: translated,
            screenRect: globalRect,
            backingScale: display.backingScale
        )
        onAction?(builder(output))
    }
}

// MARK: - Liquid Glass 截图悬浮工具栏

struct ScreenshotFloatingToolbarView: View {
    @ObservedObject var model: ScreenshotToolbarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 主栏：选择/编辑 + 标注工具 + 撤销重做 + 钉住 / 保存 / 复制 / 取消
            HStack(spacing: 4) {
                selectToolButton
                ForEach(ScreenshotToolbarModel.screenshotTools) { tool in
                    toolButton(tool)
                }

                toolbarDivider

                iconButton("arrow.uturn.backward", help: "撤销 (⌘Z)", disabled: !model.canUndo) {
                    model.onUndo?()
                }
                iconButton("arrow.uturn.forward", help: "重做 (⇧⌘Z)", disabled: !model.canRedo) {
                    model.onRedo?()
                }

                toolbarDivider

                iconButton("pin.fill", help: "钉住悬浮在屏幕上 (P)", tint: .orange) {
                    model.onPin?()
                }
                iconButton("square.and.arrow.down", help: "保存到默认目录 (⌘S，按住 ⇧ 另存为)") {
                    let shift = NSEvent.modifierFlags.contains(.shift)
                    model.onSave?(shift)
                }
                iconButton("xmark", help: "取消 (⎋)", tint: .secondary) {
                    model.onCancel?()
                }

                Button {
                    model.onCopy?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11.5, weight: .bold))
                        Text("复制")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("复制到剪贴板并完成 (↩ / 双击选区)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.26), radius: 14, y: 5)

            // 二级属性栏：激活任意标注工具或选中已有标注时展开
            if model.showsSecondaryBar {
                HStack(spacing: 10) {
                    // 颜色选择（按选中标注或当前工具是否支持颜色决定）
                    if model.showsColorPicker {
                        HStack(spacing: 5) {
                            ForEach(ImageAnnotationColor.presets) { preset in
                                Button {
                                    model.activeColorHex = preset.hex
                                    model.onColorChange?(preset.hex)
                                } label: {
                                    Circle()
                                        .fill(Color(nsColor: preset.nsColor))
                                        .frame(width: 15, height: 15)
                                        .overlay(
                                            Circle().strokeBorder(
                                                model.activeColorHex == preset.hex ? Color.accentColor : Color.primary.opacity(0.25),
                                                lineWidth: model.activeColorHex == preset.hex ? 2.2 : 0.8
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(preset.name)
                            }
                        }
                        toolbarDivider
                    }

                    // 三档粗细/尺寸
                    HStack(spacing: 6) {
                        strokeDot(scale: 0.68, diameter: 6, label: "细")
                        strokeDot(scale: 1.0, diameter: 9, label: "中")
                        strokeDot(scale: 1.55, diameter: 12, label: "粗")
                    }

                    // 自定义序号值控制（当前为序号工具或选中了某个序号徽章）
                    if model.activeTool == .step || model.selectedStepNumber != nil {
                        toolbarDivider
                        stepNumberStepper
                    }

                    if model.hasSelectedAnnotation {
                        toolbarDivider
                        Button {
                            model.onDeleteSelected?()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.red)
                                .frame(width: 22, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("删除选中标注 (⌫)")
                    }

                    if !model.activeToolHint.isEmpty {
                        toolbarDivider
                        Text(model.activeToolHint)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.20), radius: 10, y: 3)
            }
        }
        .fixedSize()
    }

    private var selectToolButton: some View {
        let active = model.activeTool == .none
        return Button {
            model.activeTool = .none
            model.onToolChange?(.none)
        } label: {
            Image(systemName: "cursorarrow")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(active ? Color.accentColor : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help("选择/移动/缩放标注或调整选区")
    }

    private var stepNumberStepper: some View {
        let value = model.selectedStepNumber ?? model.nextStepNumber
        let label = model.selectedStepNumber != nil ? "当前序号" : "下一序号"
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Button {
                model.onStepNumberAdjusted?(max(0, value - 1))
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(value <= 0)

            Text("\(value)")
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .frame(minWidth: 22)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            Button {
                model.onStepNumberAdjusted?(min(999, value + 1))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(value >= 999)
        }
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 2)
    }

    private func toolButton(_ tool: ImageAnnotationTool) -> some View {
        let active = model.activeTool == tool
        return Button {
            let next: ImageAnnotationTool = active ? .none : tool
            model.activeTool = next
            model.onToolChange?(next)
        } label: {
            Image(systemName: tool.symbolName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(active ? Color.accentColor : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(tool.title)
    }

    private func iconButton(_ symbol: String,
                            help: String,
                            tint: Color = .primary,
                            disabled: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : tint)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func strokeDot(scale: CGFloat, diameter: CGFloat, label: String) -> some View {
        let selected = abs(model.strokeScale - scale) < 0.05
        return Button {
            model.strokeScale = scale
            model.onStrokeChange?(scale)
        } label: {
            Circle()
                .fill(selected ? Color.accentColor : Color.primary.opacity(0.42))
                .frame(width: diameter, height: diameter)
                .frame(width: 18, height: 18)
                .background(
                    Circle().fill(selected ? Color.accentColor.opacity(0.16) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(label)
    }
}
