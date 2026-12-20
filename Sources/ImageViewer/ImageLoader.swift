import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import AppKit

/// 图片元数据（阶段 0 零像素探测结果）。
struct ImageMetadata {
    let url: URL
    let fileSize: Int64
    /// 应用 EXIF 方向后的展示像素尺寸
    let pixelWidth: Int
    let pixelHeight: Int
    let orientation: Int
    let bitsPerComponent: Int
    let colorModel: String
    let frameCount: Int
    let isAnimated: Bool
    let isMultiPage: Bool
    let isSVG: Bool
    let isRAW: Bool
    let formatName: String

    var pixelSize: CGSize {
        CGSize(width: max(1, pixelWidth), height: max(1, pixelHeight))
    }

    /// 解码为 8-bit RGBA 后的估算位图字节数
    var estimatedDecodedBytes: Int64 {
        Int64(pixelWidth) * Int64(pixelHeight) * 4
    }

    /// 超过 8192 px 或解码体积超过 64 MB 的大图走 CATiledLayer 分块渲染
    var needsTiledRendering: Bool {
        max(pixelWidth, pixelHeight) > 8192 || estimatedDecodedBytes > 64 * 1024 * 1024
    }

    var resolutionText: String {
        if isSVG { return "矢量 SVG" }
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        return "\(pixelWidth) × \(pixelHeight)"
    }
}

/// 高性能两阶段图片加载器：
/// - 阶段 0：零像素读取元数据（< 2ms）
/// - 阶段 1：屏幕级降采样预览图（50–150ms，内存 ≤ 40MB），用于首屏秒开与翻页预加载
/// - 阶段 2：按需解码全分辨率 8-bit Display P3 / sRGB 位图，供 CATiledLayer 切片渲染
final class ImageLoader {

    static let shared = ImageLoader()

    private struct CacheEntry {
        let image: CGImage
        let bytes: Int
        var lastAccess: UInt64
    }

    private let decodeQueue = DispatchQueue(label: "clipstats.image.decode", qos: .userInitiated, attributes: .concurrent)
    private let prefetchQueue = DispatchQueue(label: "clipstats.image.prefetch", qos: .utility)
    private let cacheLock = NSLock()

    private var previewCache: [String: CacheEntry] = [:]
    private var previewBytes = 0
    private let maxPreviewBytes = 180 * 1024 * 1024

    private var fullCache: [String: CacheEntry] = [:]
    private var fullBytes = 0
    /// 允许缓存单张超大原图（最高 ~600MB）；切图或内存吃紧时立刻释放旧原图
    private let maxFullBytes = 640 * 1024 * 1024

    private var accessCounter: UInt64 = 0
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private let ciContext = CIContext()

    private init() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            self?.evictAll()
        }
        source.resume()
        memoryPressureSource = source
    }

    /// 统一屏幕级预览图尺寸计算，保证首屏加载与邻近预加载命中同一缓存键。
    static func preferredPreviewPixelSize(for window: NSWindow? = nil) -> Int {
        let screen = window?.screen ?? NSScreen.main
        let longest = max(screen?.frame.width ?? 1920, screen?.frame.height ?? 1080)
        let scale = window?.backingScaleFactor ?? screen?.backingScaleFactor ?? 2.0
        return max(2560, min(Int(longest * scale), 4096))
    }

    // MARK: - 阶段 0：元数据

    func probe(url: URL, pageIndex: Int = 0) -> ImageMetadata? {
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let ext = url.pathExtension.uppercased()

        if ImageFormats.isSVG(url) {
            return ImageMetadata(
                url: url,
                fileSize: fileSize,
                pixelWidth: 1200,
                pixelHeight: 900,
                orientation: 1,
                bitsPerComponent: 8,
                colorModel: "Vector",
                frameCount: 1,
                isAnimated: false,
                isMultiPage: false,
                isSVG: true,
                isRAW: false,
                formatName: "SVG"
            )
        }

        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }

        let count = max(1, CGImageSourceGetCount(source))
        let clampedIndex = min(max(0, pageIndex), count - 1)
        let props = (CGImageSourceCopyPropertiesAtIndex(source, clampedIndex, nil) as? [CFString: Any]) ?? [:]

        var width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let depth = props[kCGImagePropertyDepth] as? Int ?? 8
        let colorModel = props[kCGImagePropertyColorModel] as? String ?? "RGB"

        // EXIF 方向 5–8 会交换宽高
        if (5...8).contains(orientation) {
            swap(&width, &height)
        }

        let animated = count > 1 && hasAnimationProperties(source: source, firstFrameProps: props)
        let multiPage = count > 1 && !animated
        let isRAW = ImageFormats.isRAW(url)
        let formatName = isRAW ? "RAW (\(ext))" : (ext.isEmpty ? "IMAGE" : ext)

        return ImageMetadata(
            url: url,
            fileSize: fileSize,
            pixelWidth: width,
            pixelHeight: height,
            orientation: orientation,
            bitsPerComponent: depth,
            colorModel: colorModel,
            frameCount: count,
            isAnimated: animated,
            isMultiPage: multiPage,
            isSVG: false,
            isRAW: isRAW,
            formatName: formatName
        )
    }

    // MARK: - 阶段 1：屏幕级降采样预览

    func loadPreview(url: URL,
                     pageIndex: Int = 0,
                     maxPixelSize: Int = 3200,
                     completion: @escaping (CGImage?) -> Void) {
        let key = cacheKey(url: url, pageIndex: pageIndex, tag: "p\(maxPixelSize)")
        if let cached = cachedPreview(for: key) {
            DispatchQueue.main.async { completion(cached) }
            return
        }

        decodeQueue.async { [weak self] in
            guard let self else { return }
            let image = self.decodePreviewSync(url: url, pageIndex: pageIndex, maxPixelSize: maxPixelSize)
            if let image {
                self.storePreview(image, for: key)
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    func decodePreviewSync(url: URL, pageIndex: Int = 0, maxPixelSize: Int = 3200) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        let isRAW = ImageFormats.isRAW(url)
        var thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
        ]
        if isRAW {
            // RAW 文件优先读内嵌 JPEG 预览图，实现 50ms 秒开
            thumbOptions[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        } else {
            thumbOptions[kCGImageSourceCreateThumbnailFromImageAlways] = true
        }

        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, pageIndex, thumbOptions as CFDictionary) {
            return thumb
        }
        // 某些非常规格式没有缩略图路径时，退回到整图解码
        return decodeFullSync(url: url, pageIndex: pageIndex, useFullRAW: false)
    }

    // MARK: - 阶段 2：全分辨率高清解码

    func loadFullImage(url: URL,
                       pageIndex: Int = 0,
                       useFullRAW: Bool = false,
                       completion: @escaping (CGImage?) -> Void) {
        let key = cacheKey(url: url, pageIndex: pageIndex, tag: useFullRAW ? "raw" : "full")
        if let cached = cachedFull(for: key) {
            DispatchQueue.main.async { completion(cached) }
            return
        }

        decodeQueue.async { [weak self] in
            guard let self else { return }
            let image = self.decodeFullSync(url: url, pageIndex: pageIndex, useFullRAW: useFullRAW)
            if let image {
                self.storeFull(image, for: key)
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    func cachedFullImage(url: URL, pageIndex: Int = 0, useFullRAW: Bool = false) -> CGImage? {
        let key = cacheKey(url: url, pageIndex: pageIndex, tag: useFullRAW ? "raw" : "full")
        return cachedFull(for: key)
    }

    func decodeFullSync(url: URL, pageIndex: Int = 0, useFullRAW: Bool = false) -> CGImage? {
        if useFullRAW && ImageFormats.isRAW(url) {
            if let rawFilter = CIRAWFilter(imageURL: url),
               let output = rawFilter.outputImage {
                let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
                if let cg = ciContext.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: space) {
                    return cg
                }
            }
        }

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        let props = (CGImageSourceCopyPropertiesAtIndex(source, pageIndex, nil) as? [CFString: Any]) ?? [:]
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let rawImage = CGImageSourceCreateImageAtIndex(source, pageIndex, decodeOptions as CFDictionary) else {
            return nil
        }

        // 若图像无需旋转且本身已是 8-bit 标准 RGB，可直接用于瓦片绘制；
        // 若是 16-bit/浮点/CMYK 或带 EXIF 旋转，归一化为 8-bit premultiplied BGRA（16-bit 内存直接减半，且绘制速度提升数倍）。
        let needsNormalize = orientation != 1
            || rawImage.bitsPerComponent > 8
            || rawImage.colorSpace?.model != .rgb
        guard needsNormalize else {
            return rawImage
        }

        if let normalized = normalizeTo8Bit(rawImage, orientation: orientation) {
            return normalized
        }
        // 超过 250M 像素且带 90°/270° EXIF 旋转时，避免回退未旋转原图被拉伸，使用带变换的高清缩略图（最高 12000px）
        if (5...8).contains(orientation) {
            return decodePreviewSync(url: url, pageIndex: pageIndex, maxPixelSize: 12000) ?? rawImage
        }
        return rawImage
    }

    // MARK: - 邻近图片预加载

    func prefetchNeighbors(around index: Int, in urls: [URL], maxPixelSize: Int = 3200) {
        guard urls.count > 1 else { return }
        let offsets = [1, -1, 2, -2]
        let targets: [URL] = offsets.compactMap { offset in
            let idx = index + offset
            guard idx >= 0, idx < urls.count else { return nil }
            let target = urls[idx]
            return ImageFormats.isSVG(target) ? nil : target
        }

        for target in targets {
            let key = cacheKey(url: target, pageIndex: 0, tag: "p\(maxPixelSize)")
            if cachedPreview(for: key) != nil { continue }
            prefetchQueue.async { [weak self] in
                guard let self, self.cachedPreview(for: key) == nil else { return }
                if let image = self.decodePreviewSync(url: target, pageIndex: 0, maxPixelSize: maxPixelSize) {
                    self.storePreview(image, for: key)
                }
            }
        }
    }

    func evictAllCaches(for url: URL) {
        let prefix = url.standardizedFileURL.path + "#"
        cacheLock.lock()
        for key in previewCache.keys where key.hasPrefix(prefix) {
            if let removed = previewCache.removeValue(forKey: key) {
                previewBytes -= removed.bytes
            }
        }
        for key in fullCache.keys where key.hasPrefix(prefix) {
            if let removed = fullCache.removeValue(forKey: key) {
                fullBytes -= removed.bytes
            }
        }
        cacheLock.unlock()
    }

    func evictFullImage(for url: URL) {
        let prefix = url.standardizedFileURL.path + "#"
        cacheLock.lock()
        let keys = fullCache.keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            if let removed = fullCache.removeValue(forKey: key) {
                fullBytes -= removed.bytes
            }
        }
        cacheLock.unlock()
    }

    func evictAll() {
        cacheLock.lock()
        previewCache.removeAll()
        previewBytes = 0
        fullCache.removeAll()
        fullBytes = 0
        cacheLock.unlock()
    }

    // MARK: - 私有辅助

    private func hasAnimationProperties(source: CGImageSource, firstFrameProps: [CFString: Any]) -> Bool {
        if let gif = firstFrameProps[kCGImagePropertyGIFDictionary] as? [CFString: Any],
           gif[kCGImagePropertyGIFUnclampedDelayTime] != nil || gif[kCGImagePropertyGIFDelayTime] != nil {
            return true
        }
        if let webp = firstFrameProps[kCGImagePropertyWebPDictionary] as? [CFString: Any],
           webp[kCGImagePropertyWebPUnclampedDelayTime] != nil || webp[kCGImagePropertyWebPDelayTime] != nil {
            return true
        }
        if let png = firstFrameProps[kCGImagePropertyPNGDictionary] as? [CFString: Any],
           png[kCGImagePropertyAPNGUnclampedDelayTime] != nil || png[kCGImagePropertyAPNGDelayTime] != nil {
            return true
        }
        return false
    }

    private func normalizeTo8Bit(_ image: CGImage, orientation: Int) -> CGImage? {
        let srcW = image.width
        let srcH = image.height
        let swapDims = (5...8).contains(orientation)
        let dstW = swapDims ? srcH : srcW
        let dstH = swapDims ? srcW : srcH

        // 超过 250M 像素（~1GB 8-bit）时不强行再建一份 CGContext 避免峰值 OOM
        guard Int64(dstW) * Int64(dstH) <= 250_000_000 else {
            return nil
        }

        let targetSpace: CGColorSpace
        if let srcSpace = image.colorSpace, srcSpace.model == .rgb, srcSpace.supportsOutput {
            targetSpace = srcSpace
        } else {
            targetSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: targetSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        let transform = orientationTransform(orientation: orientation, width: CGFloat(dstW), height: CGFloat(dstH))
        ctx.concatenate(transform)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage()
    }

    private func orientationTransform(orientation: Int, width: CGFloat, height: CGFloat) -> CGAffineTransform {
        switch orientation {
        case 2: // 水平翻转
            return CGAffineTransform(translationX: width, y: 0).scaledBy(x: -1, y: 1)
        case 3: // 180°
            return CGAffineTransform(translationX: width, y: height).rotated(by: .pi)
        case 4: // 垂直翻转
            return CGAffineTransform(translationX: 0, y: height).scaledBy(x: 1, y: -1)
        case 5: // 转置
            return CGAffineTransform(translationX: width, y: height).rotated(by: .pi / 2).scaledBy(x: -1, y: 1)
        case 6: // 顺时针 90°
            return CGAffineTransform(translationX: 0, y: height).rotated(by: -.pi / 2)
        case 7: // 横向转置
            return CGAffineTransform(translationX: 0, y: 0).rotated(by: -.pi / 2).scaledBy(x: -1, y: 1)
        case 8: // 逆时针 90°
            return CGAffineTransform(translationX: width, y: 0).rotated(by: .pi / 2)
        default:
            return .identity
        }
    }

    private func cacheKey(url: URL, pageIndex: Int, tag: String) -> String {
        "\(url.standardizedFileURL.path)#\(pageIndex)#\(tag)"
    }

    private func imageByteSize(_ image: CGImage) -> Int {
        max(1, image.bytesPerRow * image.height)
    }

    private func cachedPreview(for key: String) -> CGImage? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard var entry = previewCache[key] else { return nil }
        accessCounter += 1
        entry.lastAccess = accessCounter
        previewCache[key] = entry
        return entry.image
    }

    private func storePreview(_ image: CGImage, for key: String) {
        let size = imageByteSize(image)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let old = previewCache.removeValue(forKey: key) {
            previewBytes -= old.bytes
        }
        accessCounter += 1
        previewCache[key] = CacheEntry(image: image, bytes: size, lastAccess: accessCounter)
        previewBytes += size
        while previewBytes > maxPreviewBytes && previewCache.count > 1 {
            guard let oldest = previewCache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key,
                  let removed = previewCache.removeValue(forKey: oldest) else { break }
            previewBytes -= removed.bytes
        }
    }

    private func cachedFull(for key: String) -> CGImage? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard var entry = fullCache[key] else { return nil }
        accessCounter += 1
        entry.lastAccess = accessCounter
        fullCache[key] = entry
        return entry.image
    }

    private func storeFull(_ image: CGImage, for key: String) {
        let size = imageByteSize(image)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let old = fullCache.removeValue(forKey: key) {
            fullBytes -= old.bytes
        }
        // 大图只保留当前一张，防止连续看几张 40MB+ 图把内存撑爆
        if size > 128 * 1024 * 1024 {
            fullCache.removeAll()
            fullBytes = 0
        }
        accessCounter += 1
        fullCache[key] = CacheEntry(image: image, bytes: size, lastAccess: accessCounter)
        fullBytes += size
        while fullBytes > maxFullBytes && fullCache.count > 1 {
            guard let oldest = fullCache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key,
                  let removed = fullCache.removeValue(forKey: oldest) else { break }
            fullBytes -= removed.bytes
        }
    }
}
