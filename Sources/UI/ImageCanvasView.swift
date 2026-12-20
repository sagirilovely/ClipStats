import AppKit
import QuartzCore
import WebKit

// MARK: - 居中裁剪视图

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let docView = documentView else { return rect }
        let docFrame = docView.frame
        if rect.width > docFrame.width {
            rect.origin.x = (docFrame.width - rect.width) * 0.5
        }
        if rect.height > docFrame.height {
            rect.origin.y = (docFrame.height - rect.height) * 0.5
        }
        return rect
    }
}

// MARK: - 支持可配置滚轮缩放/轴向滚动的 NSScrollView 子类

private final class ImageScrollView: NSScrollView {
    /// 返回 true 表示事件已消费；返回 false 交由 NSScrollView 原生滚轮滚动。
    var onScrollWheel: ((NSEvent) -> Bool)?

    override func scrollWheel(with event: NSEvent) {
        if onScrollWheel?(event) == true {
            return
        }
        super.scrollWheel(with: event)
    }
}

// MARK: - 无淡入闪屏的 CATiledLayer（彻底绕过 Metal 16,384 px 单纹理硬上限）

private final class ImageTiledLayer: CATiledLayer {
    private let lock = NSLock()
    private var fullImage: CGImage?
    private var imagePixelSize: CGSize = .zero

    override class func fadeDuration() -> CFTimeInterval { 0 }

    func configure(fullImage: CGImage?, pixelSize: CGSize) {
        lock.lock()
        self.fullImage = fullImage
        self.imagePixelSize = pixelSize
        lock.unlock()

        let longest = max(pixelSize.width, pixelSize.height)
        let lod = max(1, Int(ceil(log2(max(1.0, longest / 512.0)))) + 1)
        levelsOfDetail = lod
        // 光栅位图 bounds == pixelSize，bias 必须为 0：缩小时逐级降采样，放大时不做无意义超采样。
        levelsOfDetailBias = 0
        tileSize = CGSize(width: 512, height: 512)
        setNeedsDisplay()
    }

    override func draw(in ctx: CGContext) {
        lock.lock()
        let image = fullImage
        let size = imagePixelSize
        lock.unlock()

        guard let image, size.width > 0, size.height > 0 else { return }

        let tileRect = ctx.boundingBoxOfClipPath
        guard !tileRect.isEmpty else { return }

        let scaleX = CGFloat(image.width) / size.width
        let scaleY = CGFloat(image.height) / size.height

        // 根据 Core Animation 实际内容的翻转态换算坐标：
        // - contentsAreFlipped() == true：ctx 原点在左上角（y 向下），与 CGImage.cropping 一致，绘制时局部翻转
        // - contentsAreFlipped() == false：ctx 原点在左下角（y 向上），裁剪需换算到左上角原点，绘制时无需翻转
        let flipped = contentsAreFlipped()
        let cropY: CGFloat = flipped
            ? floor(tileRect.minY * scaleY)
            : floor((size.height - tileRect.maxY) * scaleY)

        let cropRect = CGRect(
            x: floor(tileRect.minX * scaleX),
            y: cropY,
            width: max(1, ceil(tileRect.width * scaleX)),
            height: max(1, ceil(tileRect.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard !cropRect.isEmpty, let tile = image.cropping(to: cropRect) else { return }

        let destY: CGFloat = flipped
            ? cropRect.minY / scaleY
            : size.height - cropRect.maxY / scaleY
        let destRect = CGRect(
            x: cropRect.minX / scaleX,
            y: destY,
            width: cropRect.width / scaleX,
            height: cropRect.height / scaleY
        )
        ctx.saveGState()
        ctx.interpolationQuality = .high
        if flipped {
            ctx.translateBy(x: destRect.minX, y: destRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(tile, in: CGRect(x: 0, y: 0, width: destRect.width, height: destRect.height))
        } else {
            ctx.draw(tile, in: destRect)
        }
        ctx.restoreGState()
    }
}

// MARK: - 视口级矢量标注叠加层（始终只占屏幕尺寸，绝不分配 12,000×12,000 纹理）

private final class ImageAnnotationOverlayView: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }

    var imageSize: CGSize = .zero
    var rotationQuarterTurns: Int = 0
    var previewSourceImage: CGImage?
    var imageToViewportTransformProvider: (() -> CGAffineTransform)?
    var forwardScrollWheel: ((NSEvent) -> Void)?
    var forwardMagnify: ((NSEvent) -> Void)?

    var activeTool: ImageAnnotationTool = .none {
        didSet {
            commitTextFieldIfNeeded()
            if activeTool != .none, selectedID != nil {
                selectedID = nil
                onSelectionChange?(nil)
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    var activeColorHex: UInt32 = ImageAnnotationColor.presets[0].hex
    var strokeScale: CGFloat = 1.0
    var nextStepNumber: Int = 1

    var annotations: [ImageAnnotation] = [] {
        didSet { needsDisplay = true }
    }
    var selectedID: UUID? {
        didSet { needsDisplay = true }
    }

    var onCommitAnnotations: (([ImageAnnotation]) -> Void)?
    var onSelectionChange: ((UUID?) -> Void)?
    var onNextStepNumberChange: ((Int) -> Void)?
    var onPanDrag: ((CGPoint, CGPoint) -> Void)?
    var onDoubleClickViewport: ((CGPoint) -> Void)?

    private enum InlineEditKind {
        case newText(imageOrigin: CGPoint)
        case editText(id: UUID)
        case editStepNumber(id: UUID)
    }

    private var draft: ImageAnnotation?
    private var dragOriginImage: CGPoint = .zero
    private var isDraggingSelection = false
    private var didMoveSelection = false
    private var resizingHandle: AnnotationEditHandle?
    private var resizeInitialAnnotation: ImageAnnotation?
    private var didResizeSelection = false
    private var isPanning = false
    private var lastPanScreenPoint: CGPoint = .zero
    private var activeTextField: NSTextField?
    private var activeInlineEdit: InlineEditKind?

    private func handlePixelScale() -> CGFloat {
        let imgToView = imageToViewportTransformProvider?() ?? .identity
        let viewScale = max(0.02, hypot(imgToView.a, imgToView.b))
        return 1.0 / viewScale
    }

    private func viewportPoint(fromImage imgPt: CGPoint) -> CGPoint {
        let imgToView = imageToViewportTransformProvider?() ?? .identity
        return imgPt.applying(imgToView)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              imageSize.width > 0, imageSize.height > 0,
              let imgToView = imageToViewportTransformProvider?() else { return }

        var all = annotations
        if let draft { all.append(draft) }
        guard !all.isEmpty else { return }

        ctx.saveGState()
        // 裁剪到当前图片在视口中的显示范围
        let imageClip = CGRect(origin: .zero, size: imageSize).applying(imgToView)
        ctx.clip(to: imageClip)
        ctx.concatenate(imgToView)

        ImageAnnotationRenderer.draw(
            annotations: all,
            selectedID: selectedID,
            handlePixelScale: handlePixelScale(),
            in: ctx,
            imageSize: imageSize,
            sourceImage: previewSourceImage
        )
        ctx.restoreGState()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if activeTool == .none {
            addCursorRect(bounds, cursor: isPanning ? .closedHand : .openHand)
        } else if activeTool == .text {
            addCursorRect(bounds, cursor: .iBeam)
        } else {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // 正在内联编辑文字或序号时锁定画布，避免误触滚轮导致输入框与目标位置脱节
        guard activeTextField == nil else { return }
        forwardScrollWheel?(event)
    }

    override func magnify(with event: NSEvent) {
        guard activeTextField == nil else { return }
        forwardMagnify?(event)
    }

    private func imagePoint(from event: NSEvent) -> CGPoint? {
        guard let imgToView = imageToViewportTransformProvider?(),
              imgToView.a * imgToView.d - imgToView.b * imgToView.c != 0 else { return nil }
        let viewPt = convert(event.locationInWindow, from: nil)
        return viewPt.applying(imgToView.inverted())
    }

    override func mouseDown(with event: NSEvent) {
        commitTextFieldIfNeeded()
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let point = imagePoint(from: event) else { return }
        let pScale = handlePixelScale()

        // 1) 无论当前是否处于绘制工具，优先命中当前选中标注的控制手柄进行缩放/改端点
        if let sel = selectedID,
           let item = annotations.first(where: { $0.id == sel }),
           let handle = item.hitTestHandle(at: point, tolerance: 10 * pScale) {
            resizingHandle = handle
            resizeInitialAnnotation = item
            didResizeSelection = false
            needsDisplay = true
            return
        }

        // 2) 双击已有序号或文字标注（限定 .step/.text，防止被后画的空心矩形/椭圆遮挡）→ 就地修改数字或文本
        if event.clickCount == 2,
           let hit = annotations.last(where: { item in
               switch item.kind {
               case .step, .text:
                   return item.hitTestBody(at: point, tolerance: 8 * pScale, hollowInterior: false)
               default:
                   return false
               }
           }) {
            if case .step(let center, _, let number, _) = hit.kind {
                selectedID = hit.id
                onSelectionChange?(hit.id)
                beginStepNumberInput(for: hit.id, currentNumber: number, atViewport: viewportPoint(fromImage: center))
                return
            }
            if case .text(_, let text, let fontSize) = hit.kind {
                selectedID = hit.id
                onSelectionChange?(hit.id)
                let box = hit.boundingBox
                let centerPt = viewportPoint(fromImage: CGPoint(x: box.midX, y: box.midY))
                beginEditExistingText(for: hit.id, currentText: text, fontSize: fontSize, centeredAtViewport: centerPt)
                return
            }
        }

        if activeTool == .none {
            if let hit = annotations.last(where: { $0.hitTestBody(at: point, tolerance: 8 * pScale, hollowInterior: true) }) {
                selectedID = hit.id
                onSelectionChange?(hit.id)
                dragOriginImage = point
                isDraggingSelection = true
                didMoveSelection = false
                return
            }
            if event.clickCount == 2 {
                onDoubleClickViewport?(viewPoint)
                return
            }
            if selectedID != nil {
                selectedID = nil
                onSelectionChange?(nil)
            }
            isPanning = true
            lastPanScreenPoint = NSEvent.mouseLocation
            NSCursor.closedHand.set()
            return
        }

        // 绘制工具模式下，单击已有标注边框/主体也可以直接选中并拖动移动（空心框仅命中边框）
        if let hit = annotations.last(where: { $0.hitTestBody(at: point, tolerance: 7 * pScale, hollowInterior: true) }) {
            selectedID = hit.id
            onSelectionChange?(hit.id)
            dragOriginImage = point
            isDraggingSelection = true
            didMoveSelection = false
            return
        }

        if selectedID != nil {
            selectedID = nil
            onSelectionChange?(nil)
        }

        if activeTool == .text {
            beginTextInput(atViewport: viewPoint, imageOrigin: point)
            return
        }

        dragOriginImage = point
        let lineWidth = ImageAnnotationRenderer.defaultLineWidth(for: imageSize, scaleMultiplier: strokeScale)
        switch activeTool {
        case .arrow:
            draft = ImageAnnotation(kind: .arrow(start: point, end: point), colorHex: activeColorHex, lineWidth: lineWidth)
        case .rectangle:
            draft = ImageAnnotation(kind: .rectangle(rect: CGRect(origin: point, size: .zero)), colorHex: activeColorHex, lineWidth: lineWidth)
        case .ellipse:
            draft = ImageAnnotation(kind: .ellipse(rect: CGRect(origin: point, size: .zero)), colorHex: activeColorHex, lineWidth: lineWidth)
        case .freehand:
            draft = ImageAnnotation(kind: .freehand(points: [point], isHighlighter: false), colorHex: activeColorHex, lineWidth: lineWidth)
        case .highlighter:
            draft = ImageAnnotation(kind: .freehand(points: [point], isHighlighter: true), colorHex: activeColorHex, lineWidth: lineWidth)
        case .mosaic:
            let block = max(8, max(imageSize.width, imageSize.height) / 140.0 * strokeScale)
            draft = ImageAnnotation(kind: .mosaic(rect: CGRect(origin: point, size: .zero), blockSize: block), colorHex: activeColorHex, lineWidth: lineWidth)
        case .blur:
            let radius = max(10, max(imageSize.width, imageSize.height) / 120.0 * strokeScale)
            draft = ImageAnnotation(kind: .blur(rect: CGRect(origin: point, size: .zero), radius: radius), colorHex: activeColorHex, lineWidth: lineWidth)
        case .step:
            let radius = ImageAnnotationRenderer.defaultStepRadius(for: imageSize, scaleMultiplier: strokeScale)
            draft = ImageAnnotation(kind: .step(center: point, pointer: nil, number: nextStepNumber, radius: radius),
                                    colorHex: activeColorHex, lineWidth: lineWidth)
        case .none, .text:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if isPanning {
            let current = NSEvent.mouseLocation
            onPanDrag?(lastPanScreenPoint, current)
            lastPanScreenPoint = current
            return
        }

        guard let point = imagePoint(from: event) else { return }

        if let handle = resizingHandle, let initial = resizeInitialAnnotation, let selectedID,
           let idx = annotations.firstIndex(where: { $0.id == selectedID }) {
            annotations[idx].applyHandleDrag(handle, to: point, initial: initial, shiftHeld: event.modifierFlags.contains(.shift))
            didResizeSelection = true
            needsDisplay = true
            return
        }

        if isDraggingSelection, let selectedID,
           let idx = annotations.firstIndex(where: { $0.id == selectedID }) {
            let dx = point.x - dragOriginImage.x
            let dy = point.y - dragOriginImage.y
            dragOriginImage = point
            annotations[idx].translate(dx: dx, dy: dy)
            didMoveSelection = true
            needsDisplay = true
            return
        }

        guard var current = draft else { return }
        let rect = CGRect(
            x: min(dragOriginImage.x, point.x),
            y: min(dragOriginImage.y, point.y),
            width: abs(point.x - dragOriginImage.x),
            height: abs(point.y - dragOriginImage.y)
        )
        switch current.kind {
        case .arrow(let start, _):
            current.kind = .arrow(start: start, end: point)
        case .rectangle:
            current.kind = .rectangle(rect: rect)
        case .ellipse:
            current.kind = .ellipse(rect: rect)
        case .freehand(var pts, let hl):
            if let last = pts.last, hypot(point.x - last.x, point.y - last.y) >= 1.5 {
                pts.append(point)
                current.kind = .freehand(points: pts, isHighlighter: hl)
            }
        case .mosaic(_, let block):
            current.kind = .mosaic(rect: rect, blockSize: block)
        case .blur(_, let radius):
            current.kind = .blur(rect: rect, radius: radius)
        case .step(let center, _, let number, let radius):
            let dist = hypot(point.x - center.x, point.y - center.y)
            current.kind = .step(center: center,
                                 pointer: dist > radius * 1.15 ? point : nil,
                                 number: number,
                                 radius: radius)
        case .text:
            break
        }
        draft = current
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            isPanning = false
            window?.invalidateCursorRects(for: self)
            NSCursor.openHand.set()
            return
        }

        if resizingHandle != nil {
            resizingHandle = nil
            resizeInitialAnnotation = nil
            if didResizeSelection {
                onCommitAnnotations?(annotations)
            }
            didResizeSelection = false
            return
        }

        if isDraggingSelection {
            isDraggingSelection = false
            if didMoveSelection {
                onCommitAnnotations?(annotations)
            }
            didMoveSelection = false
            return
        }

        guard let finished = draft else { return }
        draft = nil
        if isMeaningful(finished) {
            annotations.append(finished)
            selectedID = finished.id
            onSelectionChange?(finished.id)
            if case .step(_, _, let placedNum, _) = finished.kind {
                nextStepNumber = min(999, placedNum + 1)
                onNextStepNumberChange?(nextStepNumber)
            }
            onCommitAnnotations?(annotations)
        }
        needsDisplay = true
    }

    private func isMeaningful(_ item: ImageAnnotation) -> Bool {
        switch item.kind {
        case .arrow(let s, let e):
            return hypot(e.x - s.x, e.y - s.y) >= 4
        case .rectangle(let r), .ellipse(let r), .mosaic(let r, _), .blur(let r, _):
            return r.width >= 4 && r.height >= 4
        case .freehand(let pts, _):
            return pts.count >= 2
        case .text(_, let text, _):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .step:
            return true
        }
    }

    // MARK: - 视口内文字标注输入（不截断、自适应对比度、Esc 真正取消）

    private func beginTextInput(atViewport viewPoint: CGPoint, imageOrigin: CGPoint) {
        commitTextFieldIfNeeded()
        let imgFontSize = ImageAnnotationRenderer.defaultFontSize(for: imageSize, scaleMultiplier: strokeScale)
        let imgToView = imageToViewportTransformProvider?() ?? .identity
        let viewScale = hypot(imgToView.a, imgToView.b)
        let screenFontSize = min(max(13, imgFontSize * viewScale), 36)

        let fieldW: CGFloat = min(260, max(160, bounds.width - 32))
        let fieldH: CGFloat = screenFontSize * 1.55 + 8
        let clampedX = min(max(12, viewPoint.x), max(12, bounds.width - fieldW - 12))
        let clampedY = min(max(56, viewPoint.y), max(56, bounds.height - fieldH - 64))

        let sample = ImageAnnotation(kind: .text(origin: imageOrigin, text: "", fontSize: imgFontSize), colorHex: activeColorHex)
        let field = NSTextField(frame: CGRect(x: clampedX, y: clampedY, width: fieldW, height: fieldH))
        field.font = NSFont.systemFont(ofSize: screenFontSize, weight: .semibold)
        field.textColor = sample.nsColor
        field.backgroundColor = sample.isLightColor
            ? NSColor.black.withAlphaComponent(0.72)
            : NSColor.white.withAlphaComponent(0.88)
        field.drawsBackground = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.placeholderString = "输入文字，回车确认 / Esc 取消"
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        activeTextField = field
        activeInlineEdit = .newText(imageOrigin: imageOrigin)
    }

    private func beginEditExistingText(for id: UUID, currentText: String, fontSize imgFontSize: CGFloat, centeredAtViewport centerPoint: CGPoint) {
        commitTextFieldIfNeeded()
        let imgToView = imageToViewportTransformProvider?() ?? .identity
        let viewScale = hypot(imgToView.a, imgToView.b)
        let screenFontSize = min(max(13, imgFontSize * viewScale), 36)

        let fieldW: CGFloat = min(260, max(160, bounds.width - 32))
        let fieldH: CGFloat = screenFontSize * 1.55 + 8
        let clampedX = min(max(12, centerPoint.x - fieldW * 0.5), max(12, bounds.width - fieldW - 12))
        let clampedY = min(max(56, centerPoint.y - fieldH * 0.5), max(56, bounds.height - fieldH - 64))

        let colorHex = annotations.first(where: { $0.id == id })?.colorHex ?? activeColorHex
        let sample = ImageAnnotation(kind: .text(origin: .zero, text: currentText, fontSize: imgFontSize), colorHex: colorHex)
        let field = NSTextField(frame: CGRect(x: clampedX, y: clampedY, width: fieldW, height: fieldH))
        field.stringValue = currentText
        field.font = NSFont.systemFont(ofSize: screenFontSize, weight: .semibold)
        field.textColor = sample.nsColor
        field.backgroundColor = sample.isLightColor
            ? NSColor.black.withAlphaComponent(0.72)
            : NSColor.white.withAlphaComponent(0.88)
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

    private func beginStepNumberInput(for id: UUID, currentNumber: Int, atViewport viewPoint: CGPoint) {
        commitTextFieldIfNeeded()
        let fieldW: CGFloat = 62
        let fieldH: CGFloat = 28
        let clampedX = min(max(12, viewPoint.x - fieldW * 0.5), max(12, bounds.width - fieldW - 12))
        let clampedY = min(max(56, viewPoint.y - fieldH * 0.5), max(56, bounds.height - fieldH - 64))

        let field = NSTextField(frame: CGRect(x: clampedX, y: clampedY, width: fieldW, height: fieldH))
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
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        guard let editKind else { return }

        switch editKind {
        case .newText(let origin):
            guard !text.isEmpty else { return }
            let imgFontSize = ImageAnnotationRenderer.defaultFontSize(for: imageSize, scaleMultiplier: strokeScale)
            let item = ImageAnnotation(
                kind: .text(origin: origin, text: text, fontSize: imgFontSize),
                colorHex: activeColorHex,
                lineWidth: ImageAnnotationRenderer.defaultLineWidth(for: imageSize, scaleMultiplier: strokeScale)
            )
            annotations.append(item)
            selectedID = item.id
            onSelectionChange?(item.id)
            onCommitAnnotations?(annotations)

        case .editText(let id):
            guard !text.isEmpty, let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
            if case .text(_, let oldText, _) = annotations[idx].kind, oldText == text { return }
            annotations[idx].updateText(text)
            onCommitAnnotations?(annotations)

        case .editStepNumber(let id):
            guard let num = Int(text), let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
            let clamped = max(0, min(999, num))
            if case .step(_, _, let oldNum, _) = annotations[idx].kind, oldNum == clamped { return }
            annotations[idx].updateStepNumber(clamped)
            nextStepNumber = min(999, clamped + 1)
            onNextStepNumberChange?(nextStepNumber)
            onCommitAnnotations?(annotations)
        }
    }

    func cancelTextFieldIfNeeded() {
        guard let field = activeTextField else { return }
        // 必须先置 nil 再 removeFromSuperview，防止 controlTextDidEndEditing 误提交
        activeTextField = nil
        activeInlineEdit = nil
        field.removeFromSuperview()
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

// MARK: - 安全隔离的 SVG 渲染视图（严格 CSP 拦截一切外网子资源 + 支持 .svgz 解压）

private final class ZoomableSVGWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // 忽略含 ⌥ / ⌃ 的组合滚轮，避免误触缩放
        if mods.contains(.option) || mods.contains(.control) {
            super.scrollWheel(with: event)
            return
        }

        let scrollWheelZoom = SettingsStore.shared.settings.imageViewerScrollWheelZoom
        if scrollWheelZoom {
            if mods.contains(.shift) {
                super.scrollWheel(with: Self.axisLockedEvent(from: event, horizontal: true))
                return
            }
            if mods.contains(.command) {
                super.scrollWheel(with: Self.axisLockedEvent(from: event, horizontal: false))
                return
            }
            // 独立横向拇指滚轮直接放行横向平移
            if !event.hasPreciseScrollingDeltas,
               abs(event.scrollingDeltaX) > 0.01,
               abs(event.scrollingDeltaY) <= 0.01 {
                super.scrollWheel(with: event)
                return
            }
            zoomWithScroll(event)
            return
        } else if mods == .command {
            zoomWithScroll(event)
            return
        }

        super.scrollWheel(with: event)
    }

    private func zoomWithScroll(_ event: NSEvent) {
        if !event.momentumPhase.isEmpty { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.010 : 0.12
        let scaled = min(max(delta * sensitivity, -0.5), 0.5)
        let next = min(max(magnification * exp(scaled), 0.2), 16.0)
        guard abs(next - magnification) > 1e-6 else { return }
        let point = convert(event.locationInWindow, from: nil)
        setMagnification(next, centeredAt: point)
    }

    /// 克隆滚动事件，清除 ⌘/⇧ 修饰位并按需将纵轴映射到横轴，使 SVG 在触控板和普通鼠标上与光栅画布表现一致。
    private static func axisLockedEvent(from event: NSEvent, horizontal: Bool) -> NSEvent {
        guard let copy = event.cgEvent?.copy() else { return event }
        copy.flags.remove([.maskCommand, .maskShift])

        if horizontal {
            if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
                copy.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: copy.getIntegerValueField(.scrollWheelEventDeltaAxis1))
                copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: copy.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
                copy.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: copy.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
            }
            copy.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
            copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
            copy.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        } else {
            copy.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
            copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
            copy.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
        }

        return NSEvent(cgEvent: copy) ?? event
    }
}

private final class SafeSVGView: NSView, WKNavigationDelegate {
    private var webView: ZoomableSVGWebView?
    private var zoomObserver: NSKeyValueObservation?
    var onZoomChange: ((CGFloat) -> Void)?

    deinit {
        zoomObserver?.invalidate()
    }

    func load(url: URL) {
        let web = ensureWebView()
        guard let rawData = try? Data(contentsOf: url) else {
            web.loadHTMLString("<html><body></body></html>", baseURL: nil)
            return
        }
        let svgData: Data
        if url.pathExtension.lowercased() == "svgz" || (rawData.count >= 2 && rawData[0] == 0x1F && rawData[1] == 0x8B) {
            svgData = Self.gunzip(rawData) ?? rawData
        } else {
            svgData = rawData
        }
        let svgMarkup = String(decoding: svgData, as: UTF8.self)
        // 通过严格 CSP 阻止任何外部 <image href="https://...">、CSS @import 与外链请求
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:;">
        <style>
          html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden;
                       display: flex; align-items: center; justify-content: center; background: transparent; }
          svg { max-width: 92vw; max-height: 82vh; width: auto; height: auto; }
        </style>
        </head>
        <body>\(svgMarkup)</body>
        </html>
        """
        web.magnification = 1.0
        web.loadHTMLString(html, baseURL: nil)
    }

    func clear() {
        zoomObserver?.invalidate()
        zoomObserver = nil
        webView?.removeFromSuperview()
        webView = nil
    }

    func setZoom(_ factor: CGFloat) {
        webView?.magnification = min(max(factor, 0.2), 16.0)
    }

    private func ensureWebView() -> ZoomableSVGWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let web = ZoomableSVGWebView(frame: bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.allowsMagnification = true
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        addSubview(web)
        zoomObserver = web.observe(\.magnification, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async {
                self?.onZoomChange?(view.magnification)
            }
        }
        self.webView = web
        return web
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .other,
           navigationAction.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    /// 零额外依赖解压 RFC 1952 gzip（.svgz）：跳过 gzip 头后交给 Foundation 内置 raw-deflate 解压。
    private static func gunzip(_ data: Data) -> Data? {
        guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 8 else { return nil }
        let flags = data[3]
        var offset = 10
        if (flags & 0x04) != 0 { // FEXTRA
            guard offset + 2 <= data.count else { return nil }
            let xlen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if (flags & 0x08) != 0 { // FNAME
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x10) != 0 { // FCOMMENT
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x02) != 0 { // FHCRC
            offset += 2
        }
        guard offset < data.count - 8 else { return nil }
        let rawDeflate = data.subdata(in: offset..<(data.count - 8))
        return try? (rawDeflate as NSData).decompressed(using: .zlib) as Data
    }
}

// MARK: - 文档容器视图（底图预览层 + 高清 CATiledLayer，支持精确旋转与尺寸同步）

private final class ImageDocumentView: NSView {
    override var isFlipped: Bool { true }

    private let previewLayer = CALayer()
    private let tiledLayer = ImageTiledLayer()

    private(set) var imageSize: CGSize = .zero
    private(set) var rotationQuarterTurns: Int = 0
    private var needsTiled = false

    var rotatedSize: CGSize {
        let turns = ((rotationQuarterTurns % 4) + 4) % 4
        return (turns == 1 || turns == 3)
            ? CGSize(width: imageSize.height, height: imageSize.width)
            : imageSize
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        // ImageDocumentView 本身已是 isFlipped = true（父层 isGeometryFlipped = true）；
        // 子层保持默认 isGeometryFlipped = false，避免双次翻转导致大瓦片图层倒置。
        previewLayer.contentsGravity = .resize
        previewLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer?.addSublayer(previewLayer)

        tiledLayer.isHidden = true
        tiledLayer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "transform": NSNull()]
        layer?.addSublayer(tiledLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(pixelSize: CGSize, needsTiled: Bool, previewImage: CGImage?, quarterTurns: Int = 0) {
        self.imageSize = pixelSize
        self.needsTiled = needsTiled
        self.rotationQuarterTurns = ((quarterTurns % 4) + 4) % 4

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.contents = previewImage
        tiledLayer.configure(fullImage: nil, pixelSize: pixelSize)
        tiledLayer.isHidden = true
        applyLayerGeometry()
        CATransaction.commit()
    }

    func updatePreviewFrame(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.contents = image
        CATransaction.commit()
    }

    func setFullImage(_ fullImage: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if needsTiled {
            tiledLayer.configure(fullImage: fullImage, pixelSize: imageSize)
            tiledLayer.isHidden = false
        } else {
            previewLayer.contents = fullImage
            tiledLayer.isHidden = true
        }
        CATransaction.commit()
    }

    func setRotation(quarterTurns: Int) {
        self.rotationQuarterTurns = ((quarterTurns % 4) + 4) % 4
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyLayerGeometry()
        CATransaction.commit()
    }

    /// 精确旋转与尺寸更新：在 flipped 坐标系中，正角度（+turns * π/2）为顺时针旋转。
    private func applyLayerGeometry() {
        let docSize = rotatedSize
        self.frame = NSRect(origin: .zero, size: docSize)
        let center = CGPoint(x: docSize.width * 0.5, y: docSize.height * 0.5)
        let angle = CGFloat(rotationQuarterTurns) * (.pi / 2)
        let transform = CATransform3DMakeRotation(angle, 0, 0, 1)

        previewLayer.bounds = CGRect(origin: .zero, size: imageSize)
        previewLayer.position = center
        previewLayer.transform = transform

        tiledLayer.bounds = CGRect(origin: .zero, size: imageSize)
        tiledLayer.position = center
        tiledLayer.transform = transform
    }
}

// MARK: - 主看图画布

final class ImageCanvasView: NSView {

    private let scrollView = ImageScrollView()
    private let documentView = ImageDocumentView()
    private let annotationOverlay = ImageAnnotationOverlayView()
    private let svgView = SafeSVGView()

    private var imageSize: CGSize = .zero
    private var isSVGMode = false
    private var didRequestFullRes = false
    private var isShowingFullRes = false
    private var needsTiled = false
    private var needsInitialFit = false
    private var boundsObserver: NSObjectProtocol?
    private var svgZoom: CGFloat = 1.0
    private var lastScrollerFlashTime: CFAbsoluteTime = 0

    var onZoomChange: ((CGFloat) -> Void)?
    var onNeedFullResolution: (() -> Void)?
    var onAnnotationsChange: (([ImageAnnotation]) -> Void)?
    var onSelectionChange: ((UUID?) -> Void)?
    var onNextStepNumberChange: ((Int) -> Void)?

    var currentMagnification: CGFloat {
        isSVGMode ? svgZoom : scrollView.magnification
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        let clipView = CenteringClipView()
        clipView.drawsBackground = false
        clipView.postsBoundsChangedNotifications = true
        scrollView.contentView = clipView
        scrollView.documentView = documentView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.01
        scrollView.maxMagnification = 32.0
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.onScrollWheel = { [weak self] event in
            self?.handleScrollWheel(event) ?? false
        }
        addSubview(scrollView)

        // 视口级透明标注叠加层：永远只占窗口视口尺寸，绝不给 20,000px 大图分配全尺寸纹理
        annotationOverlay.frame = bounds
        annotationOverlay.autoresizingMask = [.width, .height]
        annotationOverlay.imageToViewportTransformProvider = { [weak self] in
            self?.currentImageToViewportTransform() ?? .identity
        }
        annotationOverlay.forwardScrollWheel = { [weak self] event in
            self?.scrollView.scrollWheel(with: event)
        }
        annotationOverlay.forwardMagnify = { [weak self] event in
            self?.scrollView.magnify(with: event)
            self?.handleZoomChanged()
        }
        annotationOverlay.onCommitAnnotations = { [weak self] items in
            self?.onAnnotationsChange?(items)
        }
        annotationOverlay.onSelectionChange = { [weak self] id in
            self?.onSelectionChange?(id)
        }
        annotationOverlay.onNextStepNumberChange = { [weak self] num in
            self?.onNextStepNumberChange?(num)
        }
        annotationOverlay.onPanDrag = { [weak self] prevScreen, currScreen in
            self?.panBy(deltaX: currScreen.x - prevScreen.x, deltaY: currScreen.y - prevScreen.y)
        }
        annotationOverlay.onDoubleClickViewport = { [weak self] viewPt in
            self?.toggleFitOrActualSize(atViewport: viewPt)
        }
        addSubview(annotationOverlay)

        svgView.frame = bounds
        svgView.autoresizingMask = [.width, .height]
        svgView.isHidden = true
        svgView.onZoomChange = { [weak self] zoom in
            guard let self, self.isSVGMode else { return }
            self.svgZoom = zoom
            self.onZoomChange?(zoom)
        }
        addSubview(svgView)

        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.handleZoomChanged()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
    }

    override func layout() {
        super.layout()
        if needsInitialFit && !isSVGMode && bounds.width > 40 && bounds.height > 40 {
            needsInitialFit = false
            zoomToFit()
            checkFullResolutionNeed()
        } else {
            annotationOverlay.needsDisplay = true
        }
    }

    // MARK: - 加载图像

    func displayRaster(pixelSize: CGSize, needsTiled: Bool, preview: CGImage?, quarterTurns: Int = 0) {
        isSVGMode = false
        svgView.isHidden = true
        svgView.clear()
        scrollView.isHidden = false
        annotationOverlay.isHidden = false

        self.imageSize = pixelSize
        self.needsTiled = needsTiled
        self.didRequestFullRes = false
        self.isShowingFullRes = false

        documentView.configure(pixelSize: pixelSize, needsTiled: needsTiled, previewImage: preview, quarterTurns: quarterTurns)
        annotationOverlay.imageSize = pixelSize
        annotationOverlay.rotationQuarterTurns = ((quarterTurns % 4) + 4) % 4
        annotationOverlay.previewSourceImage = preview
        annotationOverlay.needsDisplay = true

        if bounds.width > 40 && bounds.height > 40 {
            needsInitialFit = false
            zoomToFit()
            checkFullResolutionNeed()
        } else {
            needsInitialFit = true
        }
    }

    func updateAnimatedFrame(_ frame: CGImage) {
        guard !isSVGMode else { return }
        documentView.updatePreviewFrame(frame)
        annotationOverlay.previewSourceImage = frame
        if !annotationOverlay.annotations.isEmpty {
            annotationOverlay.needsDisplay = true
        }
    }

    func applyFullResolution(_ image: CGImage) {
        guard !isSVGMode else { return }
        isShowingFullRes = true
        documentView.setFullImage(image)
    }

    func displaySVG(url: URL) {
        isSVGMode = true
        scrollView.isHidden = true
        annotationOverlay.isHidden = true
        svgView.isHidden = false
        svgZoom = 1.0
        svgView.load(url: url)
        onZoomChange?(1.0)
    }

    // MARK: - 标注状态同步

    func setAnnotationTool(_ tool: ImageAnnotationTool) {
        annotationOverlay.activeTool = tool
    }

    func setAnnotationColor(_ hex: UInt32) {
        annotationOverlay.activeColorHex = hex
    }

    func setStrokeScale(_ scale: CGFloat) {
        annotationOverlay.strokeScale = scale
    }

    func setNextStepNumber(_ number: Int) {
        annotationOverlay.nextStepNumber = max(0, min(999, number))
    }

    func setAnnotations(_ items: [ImageAnnotation]) {
        annotationOverlay.annotations = items
    }

    func setSelectedAnnotation(_ id: UUID?) {
        annotationOverlay.selectedID = id
    }

    func commitActiveTextIfNeeded() {
        annotationOverlay.commitTextFieldIfNeeded()
    }

    func cancelActiveTextIfNeeded() {
        annotationOverlay.cancelTextFieldIfNeeded()
    }

    func setRotation(quarterTurns: Int) {
        guard !isSVGMode else { return }
        documentView.setRotation(quarterTurns: quarterTurns)
        annotationOverlay.rotationQuarterTurns = ((quarterTurns % 4) + 4) % 4
        zoomToFit()
        annotationOverlay.needsDisplay = true
    }

    // MARK: - 缩放与平移控制

    func zoomToFit() {
        if isSVGMode {
            svgZoom = 1.0
            svgView.setZoom(1.0)
            onZoomChange?(1.0)
            return
        }
        let docSize = documentView.rotatedSize
        guard docSize.width > 0, docSize.height > 0,
              bounds.width > 40, bounds.height > 40 else {
            needsInitialFit = true
            return
        }
        let padX: CGFloat = 32
        let padY: CGFloat = 104
        let availW = max(100, bounds.width - padX)
        let availH = max(100, bounds.height - padY)
        let fit = min(availW / docSize.width, availH / docSize.height)
        scrollView.minMagnification = min(0.04, max(0.002, fit * 0.25))

        let scaleFactor = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let actualScale = 1.0 / scaleFactor
        let target = min(fit, actualScale)
        scrollView.magnification = min(max(target, scrollView.minMagnification), scrollView.maxMagnification)
        centerDocument()
        handleZoomChanged()
    }

    func zoomToActualSize() {
        if isSVGMode {
            svgZoom = 1.0
            svgView.setZoom(1.0)
            onZoomChange?(1.0)
            return
        }
        let scaleFactor = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let target = 1.0 / scaleFactor
        let center = CGPoint(x: documentView.visibleRect.midX, y: documentView.visibleRect.midY)
        scrollView.setMagnification(target, centeredAt: center)
        handleZoomChanged()
    }

    func zoomIn() {
        if isSVGMode {
            svgZoom = min(16.0, svgZoom * 1.25)
            svgView.setZoom(svgZoom)
            onZoomChange?(svgZoom)
            return
        }
        let next = min(scrollView.maxMagnification, scrollView.magnification * 1.3)
        let center = CGPoint(x: documentView.visibleRect.midX, y: documentView.visibleRect.midY)
        scrollView.setMagnification(next, centeredAt: center)
        handleZoomChanged()
    }

    func zoomOut() {
        if isSVGMode {
            svgZoom = max(0.2, svgZoom / 1.25)
            svgView.setZoom(svgZoom)
            onZoomChange?(svgZoom)
            return
        }
        let next = max(scrollView.minMagnification, scrollView.magnification / 1.3)
        let center = CGPoint(x: documentView.visibleRect.midX, y: documentView.visibleRect.midY)
        scrollView.setMagnification(next, centeredAt: center)
        handleZoomChanged()
    }

    private enum ScrollAxis {
        case vertical
        case horizontal
    }

    private func handleScrollWheel(_ event: NSEvent) -> Bool {
        guard !isSVGMode else { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // 含 ⌥ / ⌃ 修饰键时不拦截缩放，交给系统默认行为
        if mods.contains(.option) || mods.contains(.control) {
            return false
        }
        if SettingsStore.shared.settings.imageViewerScrollWheelZoom {
            // 纯滚轮缩放模式：⇧+滚轮左右滚动、⌘+滚轮上下滚动、无修饰滚轮以光标位置为中心缩放
            if mods.contains(.shift) {
                handleAxisScroll(event, axis: .horizontal)
                return true
            }
            if mods.contains(.command) {
                handleAxisScroll(event, axis: .vertical)
                return true
            }
            // 独立横向滚轮（如拇指滚轮/倾斜滚轮）保持自然横向平移
            if !event.hasPreciseScrollingDeltas,
               abs(event.scrollingDeltaX) > 0.01,
               abs(event.scrollingDeltaY) <= 0.01 {
                handleAxisScroll(event, axis: .horizontal)
                return true
            }
            handleScrollZoom(event)
            return true
        } else {
            // 传统模式：⌘+滚轮以光标位置为中心缩放，其余交给系统原生滚动
            if mods == .command {
                handleScrollZoom(event)
                return true
            }
            return false
        }
    }

    private func handleScrollZoom(_ event: NSEvent) {
        guard !isSVGMode else { return }
        // 忽略触控板抬手后的惯性阶段，防止缩放刹不住车
        if !event.momentumPhase.isEmpty { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.010 : 0.12
        let scaled = min(max(delta * sensitivity, -0.5), 0.5)
        let factor = exp(scaled)
        let next = min(max(scrollView.magnification * factor, scrollView.minMagnification), scrollView.maxMagnification)
        guard abs(next - scrollView.magnification) > 1e-6 else { return }
        let pointInDoc = documentView.convert(event.locationInWindow, from: nil)
        scrollView.setMagnification(next, centeredAt: pointInDoc)
        handleZoomChanged()
    }

    private func handleAxisScroll(_ event: NSEvent, axis: ScrollAxis) {
        guard !isSVGMode else { return }
        let rawDelta: CGFloat
        switch axis {
        case .vertical:
            rawDelta = event.scrollingDeltaY
        case .horizontal:
            // macOS 对有级鼠标滚轮按住 Shift 时会自动将 Y 转到 X；触控板或部分鼠标驱动仍保留在 Y，两者统一兼容
            rawDelta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX
                : event.scrollingDeltaY
        }
        guard abs(rawDelta) > 0.001 else { return }

        let pointsDelta = event.hasPreciseScrollingDeltas ? rawDelta : (rawDelta * 32.0)
        let mag = max(0.002, scrollView.magnification)
        let docDelta = pointsDelta / mag

        let current = scrollView.contentView.bounds.origin
        var origin = current
        switch axis {
        case .vertical:
            origin.y -= docDelta
        case .horizontal:
            origin.x -= docDelta
        }

        let constrained = scrollView.contentView.constrainBoundsRect(
            NSRect(origin: origin, size: scrollView.contentView.bounds.size)
        )
        guard abs(constrained.origin.x - current.x) > 0.01 || abs(constrained.origin.y - current.y) > 0.01 else {
            return
        }
        scrollView.contentView.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastScrollerFlashTime > 0.25 {
            lastScrollerFlashTime = now
            scrollView.flashScrollers()
        }
        annotationOverlay.needsDisplay = true
    }

    private func toggleFitOrActualSize(atViewport viewPt: CGPoint) {
        let scaleFactor = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let actualScale = 1.0 / scaleFactor
        if abs(scrollView.magnification - actualScale) < 0.04 {
            zoomToFit()
        } else {
            let docPt = documentView.convert(viewPt, from: annotationOverlay)
            scrollView.setMagnification(actualScale, centeredAt: docPt)
            handleZoomChanged()
        }
    }

    private func panBy(deltaX: CGFloat, deltaY: CGFloat) {
        guard !isSVGMode else { return }
        let mag = max(0.002, scrollView.magnification)
        var origin = scrollView.contentView.bounds.origin
        origin.x -= deltaX / mag
        origin.y += deltaY / mag
        let constrained = scrollView.contentView.constrainBoundsRect(
            NSRect(origin: origin, size: scrollView.contentView.bounds.size)
        )
        scrollView.contentView.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        annotationOverlay.needsDisplay = true
    }

    private func centerDocument() {
        let vis = scrollView.contentView.bounds
        let docSize = documentView.rotatedSize
        let x = (docSize.width - vis.width) * 0.5
        let y = (docSize.height - vis.height) * 0.5
        scrollView.contentView.scroll(to: CGPoint(x: x, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// 精确计算「未旋转原图像素坐标 → 视口坐标」的仿射变换，支持任意缩放、滚动与 90° 倍数旋转。
    private func currentImageToViewportTransform() -> CGAffineTransform {
        let vis = scrollView.contentView.bounds
        guard vis.width > 0, vis.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .identity
        }
        let docSize = documentView.rotatedSize
        let scaleX = annotationOverlay.bounds.width / vis.width
        let scaleY = annotationOverlay.bounds.height / vis.height
        let angle = CGFloat(documentView.rotationQuarterTurns) * (.pi / 2)

        // 1. 原图像素 → 旋转后文档坐标
        var imgToDoc = CGAffineTransform.identity
        imgToDoc = imgToDoc.translatedBy(x: docSize.width * 0.5, y: docSize.height * 0.5)
        imgToDoc = imgToDoc.rotated(by: angle)
        imgToDoc = imgToDoc.translatedBy(x: -imageSize.width * 0.5, y: -imageSize.height * 0.5)

        // 2. 文档坐标 → 视口坐标
        let docToView = CGAffineTransform(scaleX: scaleX, y: scaleY)
            .translatedBy(x: -vis.minX, y: -vis.minY)

        return imgToDoc.concatenating(docToView)
    }

    private func handleZoomChanged() {
        annotationOverlay.needsDisplay = true
        let scaleFactor = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelPercent = isSVGMode ? svgZoom : (scrollView.magnification * scaleFactor)
        onZoomChange?(pixelPercent)
        checkFullResolutionNeed()
    }

    private func checkFullResolutionNeed() {
        guard !isSVGMode, !didRequestFullRes, !isShowingFullRes else { return }
        let scaleFactor = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let renderedLongSide = max(imageSize.width, imageSize.height) * scrollView.magnification * scaleFactor
        if !needsTiled || renderedLongSide >= 2400 {
            didRequestFullRes = true
            onNeedFullResolution?()
        }
    }
}
