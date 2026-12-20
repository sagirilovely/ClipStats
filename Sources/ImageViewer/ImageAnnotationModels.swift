import Foundation
import AppKit
import CoreGraphics
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

// MARK: - 标注工具与模型

enum ImageAnnotationTool: String, CaseIterable, Identifiable {
    case none
    case arrow
    case rectangle
    case ellipse
    case freehand
    case highlighter
    case text
    case step
    case mosaic
    case blur

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "浏览"
        case .arrow: return "箭头"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .freehand: return "画笔"
        case .highlighter: return "荧光笔"
        case .text: return "文字"
        case .step: return "序号"
        case .mosaic: return "马赛克"
        case .blur: return "模糊"
        }
    }

    var symbolName: String {
        switch self {
        case .none: return "hand.raised"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .freehand: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .text: return "textformat"
        case .step: return "1.circle.fill"
        case .mosaic: return "squareshape.split.3x3"
        case .blur: return "aqi.medium"
        }
    }
}

struct ImageAnnotationColor: Equatable, Hashable, Identifiable {
    let id: String
    let hex: UInt32
    let name: String

    var cgColor: CGColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var nsColor: NSColor {
        NSColor(cgColor: cgColor) ?? .systemRed
    }

    static let presets: [ImageAnnotationColor] = [
        ImageAnnotationColor(id: "red", hex: 0xFF3B30, name: "红"),
        ImageAnnotationColor(id: "orange", hex: 0xFF9500, name: "橙"),
        ImageAnnotationColor(id: "yellow", hex: 0xFFCC00, name: "黄"),
        ImageAnnotationColor(id: "green", hex: 0x34C759, name: "绿"),
        ImageAnnotationColor(id: "blue", hex: 0x0A84FF, name: "蓝"),
        ImageAnnotationColor(id: "white", hex: 0xFFFFFF, name: "白"),
        ImageAnnotationColor(id: "black", hex: 0x1C1C1E, name: "黑"),
    ]
}

/// 选中标注的交互控制手柄类型（截图、贴图、图片查看器三方共用）
enum AnnotationEditHandle: Equatable, Hashable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case arrowStart, arrowEnd
    case stepPointer, stepRadius
}

/// 单个矢量标注。所有坐标统一采用「原图未旋转、左上角为原点」的像素坐标（与缩放无关）。
struct ImageAnnotation: Identifiable, Equatable {
    enum Kind: Equatable {
        case arrow(start: CGPoint, end: CGPoint)
        case rectangle(rect: CGRect)
        case ellipse(rect: CGRect)
        case freehand(points: [CGPoint], isHighlighter: Bool)
        case text(origin: CGPoint, text: String, fontSize: CGFloat)
        /// 序号徽章：单击放置纯圆形序号，拖拽可拉出指向目标的尖角气泡
        case step(center: CGPoint, pointer: CGPoint?, number: Int, radius: CGFloat)
        case mosaic(rect: CGRect, blockSize: CGFloat)
        case blur(rect: CGRect, radius: CGFloat)
    }

    /// 计算下一个自动递增的序号值（取现有最大序号 + 1，没有则从 1 开始，封顶 999）
    static func nextStepNumber(in annotations: [ImageAnnotation]) -> Int {
        var maxNum = 0
        for item in annotations {
            if case .step(_, _, let n, _) = item.kind {
                maxNum = max(maxNum, n)
            }
        }
        return min(999, maxNum + 1)
    }

    var supportsColor: Bool {
        switch kind {
        case .mosaic, .blur: return false
        default: return true
        }
    }

    let id: UUID
    var kind: Kind
    var colorHex: UInt32
    /// 原图像素坐标系下的线宽
    var lineWidth: CGFloat

    init(id: UUID = UUID(), kind: Kind, colorHex: UInt32 = 0xFF3B30, lineWidth: CGFloat = 4) {
        self.id = id
        self.kind = kind
        self.colorHex = colorHex
        self.lineWidth = lineWidth
    }

    var cgColor: CGColor {
        let r = CGFloat((colorHex >> 16) & 0xFF) / 255.0
        let g = CGFloat((colorHex >> 8) & 0xFF) / 255.0
        let b = CGFloat(colorHex & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var nsColor: NSColor {
        NSColor(cgColor: cgColor) ?? .systemRed
    }

    var isLightColor: Bool {
        let r = CGFloat((colorHex >> 16) & 0xFF) / 255.0
        let g = CGFloat((colorHex >> 8) & 0xFF) / 255.0
        let b = CGFloat(colorHex & 0xFF) / 255.0
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62
    }

    /// 包围盒（与实际绘制尺寸一致，用于点击选中与虚线选框）
    var boundingBox: CGRect {
        let pad = max(12, lineWidth * 2)
        switch kind {
        case .arrow(let s, let e):
            return CGRect(x: min(s.x, e.x), y: min(s.y, e.y),
                          width: abs(e.x - s.x), height: abs(e.y - s.y)).insetBy(dx: -pad, dy: -pad)
        case .rectangle(let r), .ellipse(let r), .mosaic(let r, _), .blur(let r, _):
            return r.standardized.insetBy(dx: -pad, dy: -pad)
        case .freehand(let pts, _):
            guard let first = pts.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        case .text(let origin, let text, let fontSize):
            let size = ImageAnnotationRenderer.measureText(text, fontSize: fontSize)
            let padX = fontSize * 0.32
            let padY = fontSize * 0.18
            return CGRect(x: origin.x - padX, y: origin.y - padY,
                          width: size.width + padX * 2, height: size.height + padY * 2)
        case .step(let center, let pointer, _, let radius):
            var box = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            if let pointer {
                let ptrRect = CGRect(x: pointer.x, y: pointer.y, width: 0, height: 0)
                box = box.union(ptrRect)
            }
            return box.insetBy(dx: -max(6, radius * 0.25), dy: -max(6, radius * 0.25))
        }
    }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        switch kind {
        case .arrow(let s, let e):
            kind = .arrow(start: CGPoint(x: s.x + dx, y: s.y + dy),
                          end: CGPoint(x: e.x + dx, y: e.y + dy))
        case .rectangle(let r):
            kind = .rectangle(rect: r.offsetBy(dx: dx, dy: dy))
        case .ellipse(let r):
            kind = .ellipse(rect: r.offsetBy(dx: dx, dy: dy))
        case .freehand(let pts, let hl):
            kind = .freehand(points: pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, isHighlighter: hl)
        case .text(let origin, let text, let size):
            kind = .text(origin: CGPoint(x: origin.x + dx, y: origin.y + dy), text: text, fontSize: size)
        case .step(let center, let pointer, let number, let radius):
            let newCenter = CGPoint(x: center.x + dx, y: center.y + dy)
            let newPointer = pointer.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            kind = .step(center: newCenter, pointer: newPointer, number: number, radius: radius)
        case .mosaic(let r, let block):
            kind = .mosaic(rect: r.offsetBy(dx: dx, dy: dy), blockSize: block)
        case .blur(let r, let radius):
            kind = .blur(rect: r.offsetBy(dx: dx, dy: dy), radius: radius)
        }
    }

    /// 返回当前标注的可拖拽编辑手柄列表（原图像素坐标系）
    func editHandles() -> [(handle: AnnotationEditHandle, point: CGPoint)] {
        switch kind {
        case .rectangle(let r), .ellipse(let r), .mosaic(let r, _), .blur(let r, _):
            let s = r.standardized
            return [
                (.topLeft, CGPoint(x: s.minX, y: s.minY)),
                (.top, CGPoint(x: s.midX, y: s.minY)),
                (.topRight, CGPoint(x: s.maxX, y: s.minY)),
                (.right, CGPoint(x: s.maxX, y: s.midY)),
                (.bottomRight, CGPoint(x: s.maxX, y: s.maxY)),
                (.bottom, CGPoint(x: s.midX, y: s.maxY)),
                (.bottomLeft, CGPoint(x: s.minX, y: s.maxY)),
                (.left, CGPoint(x: s.minX, y: s.midY)),
            ]
        case .arrow(let start, let end):
            return [(.arrowStart, start), (.arrowEnd, end)]
        case .step(let center, let pointer, _, let radius):
            let rimPt = CGPoint(x: center.x + radius * 0.7071, y: center.y + radius * 0.7071)
            if let pointer {
                return [(.stepPointer, pointer), (.stepRadius, rimPt)]
            }
            return [(.stepRadius, rimPt)]
        case .freehand(let pts, _):
            guard let s = freehandSelectionBox(pts) else { return [] }
            return [
                (.topLeft, CGPoint(x: s.minX, y: s.minY)),
                (.topRight, CGPoint(x: s.maxX, y: s.minY)),
                (.bottomRight, CGPoint(x: s.maxX, y: s.maxY)),
                (.bottomLeft, CGPoint(x: s.minX, y: s.maxY)),
            ]
        case .text:
            let box = boundingBox
            return [(.bottomRight, CGPoint(x: box.maxX, y: box.maxY))]
        }
    }

    /// 命中检测控制手柄（tolerance 为原图像素容差）
    func hitTestHandle(at point: CGPoint, tolerance: CGFloat) -> AnnotationEditHandle? {
        for entry in editHandles() {
            if hypot(point.x - entry.point.x, point.y - entry.point.y) <= tolerance {
                return entry.handle
            }
        }
        return nil
    }

    /// 精准主体命中检测。`hollowInterior == true` 时矩形/椭圆仅命中边框，方便用户在空心框内继续画新框。
    func hitTestBody(at point: CGPoint, tolerance: CGFloat, hollowInterior: Bool) -> Bool {
        let tol = max(tolerance, lineWidth * 1.4)
        switch kind {
        case .rectangle(let r):
            let s = r.standardized
            let outer = s.insetBy(dx: -tol, dy: -tol)
            guard outer.contains(point) else { return false }
            if hollowInterior && s.width > tol * 2.4 && s.height > tol * 2.4 {
                let inner = s.insetBy(dx: tol, dy: tol)
                return !inner.contains(point)
            }
            return true

        case .ellipse(let r):
            let s = r.standardized
            let rx = max(1, s.width * 0.5)
            let ry = max(1, s.height * 0.5)
            let nx = (point.x - s.midX) / rx
            let ny = (point.y - s.midY) / ry
            let normDist = hypot(nx, ny)
            let band = tol / max(1, min(rx, ry))
            if hollowInterior && min(rx, ry) > tol * 1.3 {
                return abs(normDist - 1.0) <= band
            }
            return normDist <= 1.0 + band

        case .arrow(let s, let e):
            return Self.distanceToSegment(point, a: s, b: e) <= max(tol, lineWidth * 1.8)

        case .freehand(let pts, let hl):
            guard pts.count >= 2 else { return false }
            let strokeTol = max(tol, lineWidth * (hl ? 2.2 : 1.5))
            for i in 1..<pts.count {
                if Self.distanceToSegment(point, a: pts[i - 1], b: pts[i]) <= strokeTol {
                    return true
                }
            }
            return false

        case .step(let center, let pointer, _, let radius):
            if hypot(point.x - center.x, point.y - center.y) <= radius + tol * 0.7 {
                return true
            }
            if let pointer, Self.distanceToSegment(point, a: center, b: pointer) <= tol {
                return true
            }
            return false

        case .text:
            return boundingBox.insetBy(dx: -tol * 0.35, dy: -tol * 0.35).contains(point)

        case .mosaic(let r, _), .blur(let r, _):
            let s = r.standardized
            let outer = s.insetBy(dx: -tol, dy: -tol)
            guard outer.contains(point) else { return false }
            if hollowInterior && s.width > tol * 2.4 && s.height > tol * 2.4 {
                return !s.insetBy(dx: tol, dy: tol).contains(point)
            }
            return true
        }
    }

    /// 无累积误差的手柄拖拽缩放/变形（每次基于拖拽起点快照 `initial` 重新计算）
    mutating func applyHandleDrag(_ handle: AnnotationEditHandle,
                                  to point: CGPoint,
                                  initial: ImageAnnotation,
                                  shiftHeld: Bool) {
        switch initial.kind {
        case .rectangle(let r):
            kind = .rectangle(rect: Self.resizedRect(r.standardized, handle: handle, to: point, keepSquare: shiftHeld))
        case .ellipse(let r):
            kind = .ellipse(rect: Self.resizedRect(r.standardized, handle: handle, to: point, keepSquare: shiftHeld))
        case .mosaic(let r, let block):
            kind = .mosaic(rect: Self.resizedRect(r.standardized, handle: handle, to: point, keepSquare: shiftHeld), blockSize: block)
        case .blur(let r, let radius):
            kind = .blur(rect: Self.resizedRect(r.standardized, handle: handle, to: point, keepSquare: shiftHeld), radius: radius)

        case .arrow(let s, let e):
            if handle == .arrowStart {
                let target = shiftHeld ? Self.snapAngle45(from: e, to: point) : point
                kind = .arrow(start: target, end: e)
            } else if handle == .arrowEnd {
                let target = shiftHeld ? Self.snapAngle45(from: s, to: point) : point
                kind = .arrow(start: s, end: target)
            }

        case .step(let center, let pointer, let number, let radius):
            if handle == .stepPointer {
                let dist = hypot(point.x - center.x, point.y - center.y)
                kind = .step(center: center, pointer: dist > radius * 1.15 ? point : nil, number: number, radius: radius)
            } else if handle == .stepRadius {
                let maxRadius = max(240, radius * 4)
                let newRadius = min(max(hypot(point.x - center.x, point.y - center.y), 9), maxRadius)
                kind = .step(center: center, pointer: pointer, number: number, radius: newRadius)
            }

        case .freehand(let pts, let hl):
            guard let origRaw = Self.rawPointsBounds(pts),
                  let origBox = initial.freehandSelectionBox(pts) else { return }
            let pad = max(4, initial.lineWidth * 0.6)
            let nextBox = Self.resizedRect(origBox, handle: handle, to: point, keepSquare: false)
            let targetRaw = CGRect(
                x: nextBox.minX + pad,
                y: nextBox.minY + pad,
                width: max(1, nextBox.width - pad * 2),
                height: max(1, nextBox.height - pad * 2)
            )
            let sx: CGFloat = origRaw.width >= 1 ? (targetRaw.width / origRaw.width) : 1
            let sy: CGFloat = origRaw.height >= 1 ? (targetRaw.height / origRaw.height) : 1
            let scaled = pts.map { p in
                CGPoint(
                    x: origRaw.width >= 1 ? (targetRaw.minX + (p.x - origRaw.minX) * sx) : targetRaw.midX,
                    y: origRaw.height >= 1 ? (targetRaw.minY + (p.y - origRaw.minY) * sy) : targetRaw.midY
                )
            }
            kind = .freehand(points: scaled, isHighlighter: hl)

        case .text(let origin, let text, let fontSize):
            guard handle == .bottomRight else { return }
            let initialBox = initial.boundingBox
            let origDiag = max(12, hypot(initialBox.width, initialBox.height))
            let dx = max(8, point.x - initialBox.minX)
            let dy = max(8, point.y - initialBox.minY)
            let ratio = hypot(dx, dy) / origDiag
            let maxFont = max(320, fontSize * 4)
            let newFontSize = min(max(fontSize * ratio, 10), maxFont)
            kind = .text(origin: origin, text: text, fontSize: newFontSize)
        }
    }

    /// 修改序号标记的数字值
    mutating func updateStepNumber(_ number: Int) {
        if case .step(let center, let pointer, _, let radius) = kind {
            kind = .step(center: center, pointer: pointer, number: max(0, min(999, number)), radius: radius)
        }
    }

    /// 修改文字标注的文本内容
    mutating func updateText(_ newText: String) {
        if case .text(let origin, _, let fontSize) = kind {
            kind = .text(origin: origin, text: newText, fontSize: fontSize)
        }
    }

    /// 按新的粗细比例同步调整当前选中标注的线宽/尺寸
    mutating func applyStrokeScale(lineWidth newLineWidth: CGFloat, fontSize newFontSize: CGFloat, stepRadius newStepRadius: CGFloat, mosaicBlock: CGFloat, blurRadius: CGFloat) {
        self.lineWidth = newLineWidth
        switch kind {
        case .text(let origin, let text, _):
            kind = .text(origin: origin, text: text, fontSize: newFontSize)
        case .step(let center, let pointer, let number, _):
            kind = .step(center: center, pointer: pointer, number: number, radius: newStepRadius)
        case .mosaic(let r, _):
            kind = .mosaic(rect: r, blockSize: mosaicBlock)
        case .blur(let r, _):
            kind = .blur(rect: r, radius: blurRadius)
        default:
            break
        }
    }

    /// 自由画笔统一的选框与手柄外接框（确保虚线框、4 角手柄与拖拽缩放基准完全重合）
    func freehandSelectionBox(_ pts: [CGPoint]) -> CGRect? {
        guard let raw = Self.rawPointsBounds(pts), raw.width >= 2 || raw.height >= 2 else { return nil }
        let pad = max(4, lineWidth * 0.6)
        return raw.insetBy(dx: -pad, dy: -pad)
    }

    private static func rawPointsBounds(_ pts: [CGPoint]) -> CGRect? {
        guard let first = pts.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func resizedRect(_ r: CGRect, handle: AnnotationEditHandle, to point: CGPoint, keepSquare: Bool) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        switch handle {
        case .topLeft:     minX = point.x; minY = point.y
        case .top:         minY = point.y
        case .topRight:    maxX = point.x; minY = point.y
        case .right:       maxX = point.x
        case .bottomRight: maxX = point.x; maxY = point.y
        case .bottom:      maxY = point.y
        case .bottomLeft:  minX = point.x; maxY = point.y
        case .left:        minX = point.x
        default:           break
        }
        if keepSquare {
            let side = max(4, max(abs(maxX - minX), abs(maxY - minY)))
            switch handle {
            case .topLeft:     minX = maxX - side; minY = maxY - side
            case .topRight:    maxX = minX + side; minY = maxY - side
            case .bottomRight: maxX = minX + side; maxY = minY + side
            case .bottomLeft:  minX = maxX - side; maxY = minY + side
            default: break
            }
        }
        return CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: max(4, abs(maxX - minX)),
            height: max(4, abs(maxY - minY))
        )
    }

    private static func snapAngle45(from anchor: CGPoint, to point: CGPoint) -> CGPoint {
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        let dist = hypot(dx, dy)
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: anchor.x + cos(angle) * dist, y: anchor.y + sin(angle) * dist)
    }

    private static func distanceToSegment(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 0.0001 { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

// MARK: - 导出格式

enum ImageExportFormat: String, CaseIterable, Identifiable {
    case png
    case jpeg
    case heic
    case tiff

    var id: String { rawValue }

    var title: String {
        switch self {
        case .png: return "PNG（无损）"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    var validExtensions: Set<String> {
        switch self {
        case .png: return ["png"]
        case .jpeg: return ["jpg", "jpeg", "jpe"]
        case .heic: return ["heic", "heif"]
        case .tiff: return ["tif", "tiff"]
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    /// 精确匹配可安全原地覆写的格式；非 PNG/JPEG/HEIC/TIFF 返回 nil（避免把 GIF/WebP/PSD/EXR 等覆写成 PNG）。
    static func exactMatch(for url: URL) -> ImageExportFormat? {
        let ext = url.pathExtension.lowercased()
        return allCases.first { $0.validExtensions.contains(ext) }
    }

    static func inferred(from url: URL) -> ImageExportFormat {
        exactMatch(for: url) ?? .png
    }
}

// MARK: - 渲染与大图防 OOM 导出器

enum ImageAnnotationRenderer {

    private static let ciContext = CIContext()

    static func defaultLineWidth(for imageSize: CGSize, scaleMultiplier: CGFloat = 1.0) -> CGFloat {
        let longest = max(imageSize.width, imageSize.height)
        return max(2.5, (longest / 340.0) * scaleMultiplier)
    }

    static func defaultFontSize(for imageSize: CGSize, scaleMultiplier: CGFloat = 1.0) -> CGFloat {
        let longest = max(imageSize.width, imageSize.height)
        return max(18, (longest / 42.0) * scaleMultiplier)
    }

    static func defaultStepRadius(for imageSize: CGSize, scaleMultiplier: CGFloat = 1.0) -> CGFloat {
        let longest = max(imageSize.width, imageSize.height)
        return max(13, (longest / 62.0) * scaleMultiplier)
    }

    /// 线程安全的 CoreText 文本尺寸测量（可在任意后台线程调用）。
    static func measureText(_ text: String, fontSize: CGFloat) -> CGSize {
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return CGSize(width: max(1, width), height: max(fontSize, ascent + descent))
    }

    /// 在「原图左上角为原点」的坐标系中绘制所有标注。
    /// `handlePixelScale` 表示「1 屏幕点对应的原图像素数」，用于保证选中手柄在任意缩放倍率下保持恒定的屏幕视觉大小。
    static func draw(annotations: [ImageAnnotation],
                     selectedID: UUID? = nil,
                     handlePixelScale: CGFloat = 1.0,
                     in ctx: CGContext,
                     imageSize: CGSize,
                     sourceImage: CGImage?) {
        guard !annotations.isEmpty else { return }

        // 第一遍：马赛克与模糊（位于矢量线条下方）
        for item in annotations {
            switch item.kind {
            case .mosaic(let rect, let blockSize):
                drawFilteredRect(rect.standardized, in: ctx, imageSize: imageSize, sourceImage: sourceImage) { ci, sampleScale in
                    let clamped = ci.clampedToExtent()
                    let filter = CIFilter(name: "CIPixellate")
                    filter?.setValue(clamped, forKey: kCIInputImageKey)
                    let scaledBlock = max(2, blockSize * sampleScale)
                    filter?.setValue(scaledBlock, forKey: kCIInputScaleKey)
                    return filter?.outputImage?.cropped(to: ci.extent) ?? ci
                }
            case .blur(let rect, let radius):
                drawFilteredRect(rect.standardized, in: ctx, imageSize: imageSize, sourceImage: sourceImage) { ci, sampleScale in
                    let clamped = ci.clampedToExtent()
                    let filter = CIFilter(name: "CIGaussianBlur")
                    filter?.setValue(clamped, forKey: kCIInputImageKey)
                    let scaledRadius = max(2, radius * sampleScale)
                    filter?.setValue(scaledRadius, forKey: kCIInputRadiusKey)
                    return filter?.outputImage?.cropped(to: ci.extent) ?? ci
                }
            default:
                break
            }
        }

        // 第二遍：矢量图形与文字
        for item in annotations {
            ctx.saveGState()
            switch item.kind {
            case .arrow(let start, let end):
                drawArrow(from: start, to: end, color: item.cgColor, lineWidth: item.lineWidth, in: ctx)

            case .rectangle(let rect):
                let r = rect.standardized
                ctx.setStrokeColor(item.cgColor)
                ctx.setLineWidth(item.lineWidth)
                ctx.setLineJoin(.round)
                ctx.stroke(r)

            case .ellipse(let rect):
                let r = rect.standardized
                ctx.setStrokeColor(item.cgColor)
                ctx.setLineWidth(item.lineWidth)
                ctx.strokeEllipse(in: r)

            case .freehand(let points, let isHighlighter):
                guard points.count >= 2 else { break }
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                if isHighlighter {
                    ctx.setBlendMode(.multiply)
                    ctx.setStrokeColor(item.cgColor.copy(alpha: 0.38) ?? item.cgColor)
                    ctx.setLineWidth(item.lineWidth * 3.4)
                } else {
                    ctx.setStrokeColor(item.cgColor)
                    ctx.setLineWidth(item.lineWidth)
                }
                let path = CGMutablePath()
                path.move(to: points[0])
                for i in 1..<points.count {
                    let prev = points[i - 1]
                    let curr = points[i]
                    let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                    path.addQuadCurve(to: mid, control: prev)
                }
                if let last = points.last {
                    path.addLine(to: last)
                }
                ctx.addPath(path)
                ctx.strokePath()

            case .text(let origin, let text, let fontSize):
                drawText(text, at: origin, fontSize: fontSize, cgColor: item.cgColor, isLight: item.isLightColor, in: ctx)

            case .step(let center, let pointer, let number, let radius):
                drawStepBadge(center: center, pointer: pointer, number: number, radius: radius,
                              cgColor: item.cgColor, isLight: item.isLightColor, in: ctx)

            case .mosaic, .blur:
                break
            }
            ctx.restoreGState()
        }

        // 第三遍：选中手柄最后置顶绘制，避免被后续叠加的标注遮挡
        if let selectedID, let selectedItem = annotations.first(where: { $0.id == selectedID }) {
            drawSelectionHandles(for: selectedItem, handlePixelScale: max(0.25, handlePixelScale), in: ctx)
        }
    }

    /// 绘制选中标注的辅助虚线框与可拖拽控制手柄（保持与缩放无关的屏幕恒定尺寸）
    private static func drawSelectionHandles(for item: ImageAnnotation,
                                             handlePixelScale: CGFloat,
                                             in ctx: CGContext) {
        let s = handlePixelScale
        ctx.saveGState()

        // 外接辅助虚线框（箭头与序号只需端点/半径手柄，不需要笨重矩形框）
        switch item.kind {
        case .rectangle(let r), .ellipse(let r), .mosaic(let r, _), .blur(let r, _):
            ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.85))
            ctx.setLineWidth(1.2 * s)
            ctx.setLineDash(phase: 0, lengths: [4.5 * s, 3.0 * s])
            ctx.stroke(r.standardized)
        case .freehand(let pts, _):
            if let box = item.freehandSelectionBox(pts) {
                ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.85))
                ctx.setLineWidth(1.2 * s)
                ctx.setLineDash(phase: 0, lengths: [4.5 * s, 3.0 * s])
                ctx.stroke(box)
            }
        case .text:
            ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.85))
            ctx.setLineWidth(1.2 * s)
            ctx.setLineDash(phase: 0, lengths: [4.5 * s, 3.0 * s])
            ctx.stroke(item.boundingBox)
        case .arrow, .step:
            break
        }
        ctx.restoreGState()

        // 控制手柄圆点
        let handleRadius = 4.2 * s
        for entry in item.editHandles() {
            let dot = CGRect(
                x: entry.point.x - handleRadius,
                y: entry.point.y - handleRadius,
                width: handleRadius * 2,
                height: handleRadius * 2
            )
            ctx.saveGState()
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fillEllipse(in: dot)
            if entry.handle == .stepRadius {
                // 序号大小缩放手柄用翠绿色区分于指向箭头手柄
                ctx.setStrokeColor(CGColor(srgbRed: 0.16, green: 0.72, blue: 0.42, alpha: 1))
            } else {
                ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1))
            }
            ctx.setLineWidth(1.5 * s)
            ctx.strokeEllipse(in: dot)
            ctx.restoreGState()
        }
    }

    private static func drawArrow(from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }

        let headLength = min(length * 0.45, max(lineWidth * 4.2, 14))
        let headAngle: CGFloat = .pi / 6.5
        let angle = atan2(dy, dx)

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * headLength * 0.65,
            y: end.y - sin(angle) * headLength * 0.65
        )
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let p1 = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let p2 = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )
        ctx.setFillColor(color)
        ctx.move(to: end)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.closePath()
        ctx.fillPath()
    }

    /// 100% 线程安全的 CoreText 文本绘制（可在主线程实时渲染，也可在后台线程高清导出）。
    private static func drawText(_ text: String, at origin: CGPoint, fontSize: CGFloat,
                                 cgColor: CGColor, isLight: Bool, in ctx: CGContext) {
        guard !text.isEmpty else { return }
        let baseFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(baseFont, fontSize, nil, .boldTrait, .boldTrait) ?? baseFont
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor,
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let height = max(fontSize, ascent + descent)

        let padX = fontSize * 0.32
        let padY = fontSize * 0.18
        let bgRect = CGRect(x: origin.x - padX, y: origin.y - padY,
                            width: width + padX * 2, height: height + padY * 2)

        let bgColor = isLight
            ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.58)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.78)
        let bgPath = CGPath(roundedRect: bgRect, cornerWidth: fontSize * 0.24, cornerHeight: fontSize * 0.24, transform: nil)
        ctx.setFillColor(bgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()

        // 当前 ctx 是左上角原点（y 向下）；CoreText 默认 y 向上，局部翻转 textMatrix 绘制字形
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: origin.x, y: origin.y + ascent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// 线程安全的序号徽章绘制：支持纯圆徽章，以及拖拽拉出的尖角指向气泡。
    private static func drawStepBadge(center: CGPoint,
                                      pointer: CGPoint?,
                                      number: Int,
                                      radius: CGFloat,
                                      cgColor: CGColor,
                                      isLight: Bool,
                                      in ctx: CGContext) {
        let rimWidth = max(1.6, radius * 0.13)
        let rimColor = isLight
            ? CGColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.72)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.94)

        // 若有拖拽指向终点，先绘制从圆边缘延伸到目标点的尖角尾巴
        if let pointer {
            let dx = pointer.x - center.x
            let dy = pointer.y - center.y
            let dist = hypot(dx, dy)
            if dist > radius * 1.15 {
                let angle = atan2(dy, dx)
                let spread: CGFloat = 0.34
                let baseR = radius * 0.88
                let leftPt = CGPoint(x: center.x + cos(angle - spread) * baseR,
                                     y: center.y + sin(angle - spread) * baseR)
                let rightPt = CGPoint(x: center.x + cos(angle + spread) * baseR,
                                      y: center.y + sin(angle + spread) * baseR)

                let tail = CGMutablePath()
                tail.move(to: leftPt)
                tail.addLine(to: pointer)
                tail.addLine(to: rightPt)
                tail.closeSubpath()

                ctx.saveGState()
                ctx.setLineJoin(.round)
                ctx.setLineWidth(rimWidth * 1.6)
                ctx.setStrokeColor(rimColor)
                ctx.addPath(tail)
                ctx.strokePath()
                ctx.setFillColor(cgColor)
                ctx.addPath(tail)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // 圆形主体 + 细白/暗描边 + 用户空间柔和外光晕（缩放任意倍数都不受设备空间阴影失真影响）
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22))
        ctx.fillEllipse(in: circleRect.insetBy(dx: -rimWidth * 0.65, dy: -rimWidth * 0.65))
        ctx.setFillColor(cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(rimColor)
        ctx.setLineWidth(rimWidth)
        ctx.strokeEllipse(in: circleRect.insetBy(dx: rimWidth * 0.5, dy: rimWidth * 0.5))
        ctx.restoreGState()

        // 居中数字（CoreText 线程安全）
        let label = "\(number)"
        let fontSize: CGFloat
        if label.count >= 3 {
            fontSize = radius * 0.78
        } else if label.count == 2 {
            fontSize = radius * 0.98
        } else {
            fontSize = radius * 1.18
        }
        let baseFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(baseFont, fontSize, nil, .boldTrait, .boldTrait) ?? baseFont
        let textColor = isLight
            ? CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1.0)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: textColor,
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, label as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let capHeight = CTFontGetCapHeight(font)

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(
            x: center.x - width * 0.5,
            y: center.y + capHeight * 0.5
        )
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawFilteredRect(_ rect: CGRect,
                                         in ctx: CGContext,
                                         imageSize: CGSize,
                                         sourceImage: CGImage?,
                                         filter: (CIImage, CGFloat) -> CIImage) {
        guard let sourceImage,
              rect.width >= 2, rect.height >= 2,
              imageSize.width > 0, imageSize.height > 0 else { return }

        let clipped = rect.intersection(CGRect(origin: .zero, size: imageSize))
        guard !clipped.isEmpty else { return }

        let scaleX = CGFloat(sourceImage.width) / imageSize.width
        let scaleY = CGFloat(sourceImage.height) / imageSize.height
        let sampleScale = min(scaleX, scaleY)
        let cropRect = CGRect(
            x: floor(clipped.minX * scaleX),
            y: floor(clipped.minY * scaleY),
            width: max(2, ceil(clipped.width * scaleX)),
            height: max(2, ceil(clipped.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height))
        guard !cropRect.isEmpty, let cropped = sourceImage.cropping(to: cropRect) else { return }

        let ciInput = CIImage(cgImage: cropped)
        let ciOutput = filter(ciInput, sampleScale)
        guard let filtered = ciContext.createCGImage(ciOutput, from: ciInput.extent) else { return }

        ctx.saveGState()
        ctx.translateBy(x: clipped.minX, y: clipped.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(filtered, in: CGRect(x: 0, y: 0, width: clipped.width, height: clipped.height))
        ctx.restoreGState()
    }

    // MARK: - 高清合成与防 OOM 导出

    static func export(sourceURL: URL,
                       pageIndex: Int,
                       useFullRAW: Bool,
                       annotations: [ImageAnnotation],
                       rotationQuarterTurns: Int,
                       format: ImageExportFormat,
                       quality: Double = 0.92,
                       maxDimension: Int? = nil,
                       to destinationURL: URL) throws {
        // 优先复用 ImageLoader 已缓存的全分辨率位图，避免峰值双倍解码占用内存
        guard let baseImage = ImageLoader.shared.cachedFullImage(url: sourceURL, pageIndex: pageIndex, useFullRAW: useFullRAW)
                ?? ImageLoader.shared.decodeFullSync(url: sourceURL, pageIndex: pageIndex, useFullRAW: useFullRAW) else {
            throw NSError(domain: "ClipStatsImage", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法解码源图片。"])
        }

        let sourceW = baseImage.width
        let sourceH = baseImage.height
        let decodedBytes = Int64(sourceW) * Int64(sourceH) * 4

        let isHuge = (max(sourceW, sourceH) > 8192 || decodedBytes > 256 * 1024 * 1024)
            && maxDimension == nil
            && format != .tiff

        if isHuge {
            do {
                try exportHugeViaCoreImage(
                    baseImage: baseImage,
                    annotations: annotations,
                    rotationQuarterTurns: rotationQuarterTurns,
                    format: format,
                    quality: quality,
                    to: destinationURL
                )
                return
            } catch {
                // Core Image GPU 导出在部分环境或色彩空间下失败时，自动回落到 CGContext + CGImageDestination 写出。
            }
        }

        let composed = try composeCGImage(
            baseImage: baseImage,
            annotations: annotations,
            rotationQuarterTurns: rotationQuarterTurns,
            maxDimension: maxDimension,
            flattenAlphaToWhite: format == .jpeg
        )
        try writeCGImage(composed, format: format, quality: quality, to: destinationURL)
    }

    /// 渲染为紧凑 PNG 数据供剪贴板使用（最长边上限 4096，避免写入数百 MB 未压缩 TIFF）。
    static func renderPasteboardPNGData(sourceURL: URL,
                                        pageIndex: Int,
                                        useFullRAW: Bool,
                                        annotations: [ImageAnnotation],
                                        rotationQuarterTurns: Int) -> Data? {
        guard let baseImage = ImageLoader.shared.cachedFullImage(url: sourceURL, pageIndex: pageIndex, useFullRAW: useFullRAW)
                ?? ImageLoader.shared.decodeFullSync(url: sourceURL, pageIndex: pageIndex, useFullRAW: useFullRAW) else {
            return nil
        }

        let cap = max(baseImage.width, baseImage.height) > 4096 ? 4096 : nil
        guard let composed = try? composeCGImage(
            baseImage: baseImage,
            annotations: annotations,
            rotationQuarterTurns: rotationQuarterTurns,
            maxDimension: cap,
            flattenAlphaToWhite: false
        ) else { return nil }

        return encodePNGData(composed)
    }

    static func encodePNGData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func composeCGImage(baseImage: CGImage,
                               annotations: [ImageAnnotation],
                               rotationQuarterTurns: Int,
                               maxDimension: Int?,
                               flattenAlphaToWhite: Bool) throws -> CGImage {
        let origW = CGFloat(baseImage.width)
        let origH = CGFloat(baseImage.height)
        let scale: CGFloat
        if let maxDimension, max(origW, origH) > CGFloat(maxDimension) {
            scale = CGFloat(maxDimension) / max(origW, origH)
        } else {
            scale = 1.0
        }

        let targetW = max(1, Int((origW * scale).rounded()))
        let targetH = max(1, Int((origH * scale).rounded()))
        let turns = ((rotationQuarterTurns % 4) + 4) % 4
        let outW = (turns == 1 || turns == 3) ? targetH : targetW
        let outH = (turns == 1 || turns == 3) ? targetW : targetH

        let colorSpace: CGColorSpace
        if let srcSpace = baseImage.colorSpace, srcSpace.model == .rgb, srcSpace.supportsOutput {
            colorSpace = srcSpace
        } else {
            colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "ClipStatsImage", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "无法分配导出画布（内存不足）。"])
        }

        ctx.interpolationQuality = .high

        if flattenAlphaToWhite {
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        }

        ctx.saveGState()
        if turns != 0 {
            ctx.translateBy(x: CGFloat(outW) * 0.5, y: CGFloat(outH) * 0.5)
            // 非翻转 CGContext 下，负角度为顺时针旋转
            ctx.rotate(by: -CGFloat(turns) * (.pi / 2))
            ctx.translateBy(x: -CGFloat(targetW) * 0.5, y: -CGFloat(targetH) * 0.5)
        }

        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        if !annotations.isEmpty {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(targetH))
            ctx.scaleBy(x: scale, y: -scale)
            draw(
                annotations: annotations,
                selectedID: nil,
                in: ctx,
                imageSize: CGSize(width: origW, height: origH),
                sourceImage: baseImage
            )
            ctx.restoreGState()
        }
        ctx.restoreGState()

        guard let result = ctx.makeImage() else {
            throw NSError(domain: "ClipStatsImage", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "合成导出图像失败。"])
        }
        return result
    }

    private static func exportHugeViaCoreImage(baseImage: CGImage,
                                               annotations: [ImageAnnotation],
                                               rotationQuarterTurns: Int,
                                               format: ImageExportFormat,
                                               quality: Double,
                                               to destinationURL: URL) throws {
        var composed = CIImage(cgImage: baseImage)
        if format == .jpeg {
            let white = CIImage(color: .white).cropped(to: composed.extent)
            composed = composed.composited(over: white)
        }

        let imgW = CGFloat(baseImage.width)
        let imgH = CGFloat(baseImage.height)

        // 1. 局部马赛克与模糊（加 clampedToExtent 消除边缘黑边）
        for item in annotations {
            switch item.kind {
            case .mosaic(let rect, let blockSize):
                let ciRect = flipRectToCI(rect.standardized, imageHeight: imgH)
                    .intersection(composed.extent)
                guard !ciRect.isEmpty else { continue }
                let region = composed.cropped(to: ciRect).clampedToExtent()
                if let filter = CIFilter(name: "CIPixellate") {
                    filter.setValue(region, forKey: kCIInputImageKey)
                    filter.setValue(max(4, blockSize), forKey: kCIInputScaleKey)
                    if let out = filter.outputImage?.cropped(to: ciRect) {
                        composed = out.composited(over: composed)
                    }
                }
            case .blur(let rect, let radius):
                let ciRect = flipRectToCI(rect.standardized, imageHeight: imgH)
                    .intersection(composed.extent)
                guard !ciRect.isEmpty else { continue }
                let region = composed.cropped(to: ciRect).clampedToExtent()
                if let filter = CIFilter(name: "CIGaussianBlur") {
                    filter.setValue(region, forKey: kCIInputImageKey)
                    filter.setValue(max(4, radius), forKey: kCIInputRadiusKey)
                    if let out = filter.outputImage?.cropped(to: ciRect) {
                        composed = out.composited(over: composed)
                    }
                }
            default:
                break
            }
        }

        // 2. 荧光笔单独走白底 multiply 叠加，普通矢量走透明底 source-over 叠加
        let highlighters = annotations.filter {
            if case .freehand(_, let hl) = $0.kind { return hl }
            return false
        }
        let regularVectors = annotations.filter {
            switch $0.kind {
            case .mosaic, .blur: return false
            case .freehand(_, let hl): return !hl
            default: return true
            }
        }

        if !highlighters.isEmpty,
           let ovCI = renderOverlayCIImage(annotations: highlighters, imageSize: CGSize(width: imgW, height: imgH), whiteBackdrop: true) {
            if let mul = CIFilter(name: "CIMultiplyCompositing") {
                mul.setValue(ovCI, forKey: kCIInputImageKey)
                mul.setValue(composed, forKey: kCIInputBackgroundImageKey)
                if let out = mul.outputImage?.cropped(to: composed.extent) {
                    composed = out
                }
            }
        }

        if !regularVectors.isEmpty,
           let ovCI = renderOverlayCIImage(annotations: regularVectors, imageSize: CGSize(width: imgW, height: imgH), whiteBackdrop: false) {
            composed = ovCI.composited(over: composed)
        }

        // 3. 顺时针旋转（EXIF 6 = 90° CW, 3 = 180°, 8 = 270° CW）
        let turns = ((rotationQuarterTurns % 4) + 4) % 4
        if turns == 1 {
            composed = composed.oriented(.right)
        } else if turns == 2 {
            composed = composed.oriented(.down)
        } else if turns == 3 {
            composed = composed.oriented(.left)
        }

        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let opts: [CIImageRepresentationOption: Any] = [qualityKey: quality]
        switch format {
        case .jpeg:
            try ciContext.writeJPEGRepresentation(of: composed, to: destinationURL, colorSpace: space, options: opts)
        case .heic:
            try ciContext.writeHEIFRepresentation(of: composed, to: destinationURL, format: .RGBA8, colorSpace: space, options: opts)
        case .png, .tiff:
            try ciContext.writePNGRepresentation(of: composed, to: destinationURL, format: .RGBA8, colorSpace: space, options: [:])
        }
    }

    private static func renderOverlayCIImage(annotations: [ImageAnnotation],
                                             imageSize: CGSize,
                                             whiteBackdrop: Bool) -> CIImage? {
        let maxOverlay: CGFloat = 4096
        let overlayScale = min(1.0, maxOverlay / max(imageSize.width, imageSize.height))
        let ovW = max(1, Int((imageSize.width * overlayScale).rounded()))
        let ovH = max(1, Int((imageSize.height * overlayScale).rounded()))
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: nil, width: ovW, height: ovH, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo) else {
            return nil
        }
        if whiteBackdrop {
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: ovW, height: ovH))
        }
        ctx.translateBy(x: 0, y: CGFloat(ovH))
        ctx.scaleBy(x: overlayScale, y: -overlayScale)
        draw(annotations: annotations, selectedID: nil, in: ctx, imageSize: imageSize, sourceImage: nil)
        guard let ovCG = ctx.makeImage() else { return nil }
        return CIImage(cgImage: ovCG)
            .transformed(by: CGAffineTransform(scaleX: imageSize.width / CGFloat(ovW),
                                               y: imageSize.height / CGFloat(ovH)))
    }

    private static func flipRectToCI(_ rect: CGRect, imageHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: imageHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func writeCGImage(_ image: CGImage,
                             format: ImageExportFormat,
                             quality: Double,
                             to destinationURL: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "ClipStatsImage", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建目标文件。"])
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "ClipStatsImage", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "写入图片文件失败。"])
        }
    }
}
