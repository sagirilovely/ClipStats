import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import VideoToolbox

// MARK: - 截屏数据结构

struct CapturedWindowInfo {
    /// AppKit 全局屏幕坐标（左下角原点）
    let frame: CGRect
    let appName: String
    let title: String
}

final class CapturedDisplay {
    let displayID: CGDirectDisplayID
    /// AppKit 全局屏幕坐标（左下角原点）
    let screenFrame: CGRect
    let backingScale: CGFloat
    let image: CGImage
    /// 按屏幕从前到后（Z-order）排序的可见窗口，已转换到 AppKit 坐标
    let windows: [CapturedWindowInfo]

    /// 按需懒加载原始像素字节供放大镜 O(1) 实时取色（避免双 5K 屏无谓拷贝 ~120MB）
    private lazy var pixelData: CFData? = image.dataProvider?.data
    private let bytesPerRow: Int
    private let bytesPerPixel: Int
    private let bitsPerComponent: Int
    private let isBGRA: Bool

    init(displayID: CGDirectDisplayID,
         screenFrame: CGRect,
         backingScale: CGFloat,
         image: CGImage,
         windows: [CapturedWindowInfo]) {
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.backingScale = backingScale
        self.image = image
        self.windows = windows
        self.bytesPerRow = image.bytesPerRow
        self.bytesPerPixel = max(1, image.bitsPerPixel / 8)
        self.bitsPerComponent = image.bitsPerComponent
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        let alpha = image.alphaInfo
        self.isBGRA = (order == .byteOrder32Little) && (alpha == .premultipliedFirst || alpha == .first || alpha == .noneSkipFirst)
    }

    /// 按原图像素坐标（左上角原点）快速采样 RGB 值
    func samplePixelRGB(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              bitsPerComponent == 8,
              let data = pixelData, bytesPerPixel >= 3 else {
            return nil
        }
        let offset = y * bytesPerRow + x * bytesPerPixel
        let totalLength = CFDataGetLength(data)
        guard offset >= 0, offset + bytesPerPixel <= totalLength,
              let ptr = CFDataGetBytePtr(data) else {
            return nil
        }
        if isBGRA {
            return (ptr[offset + 2], ptr[offset + 1], ptr[offset])
        }
        if image.alphaInfo == .premultipliedFirst || image.alphaInfo == .first || image.alphaInfo == .noneSkipFirst {
            guard bytesPerPixel >= 4 else { return nil }
            return (ptr[offset + 1], ptr[offset + 2], ptr[offset + 3])
        }
        return (ptr[offset], ptr[offset + 1], ptr[offset + 2])
    }
}

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case noDisplaysAvailable
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未授予「录屏与系统录音」权限，无法截取屏幕。"
        case .noDisplaysAvailable:
            return "未检测到可截取的显示器。"
        case .captureFailed(let detail):
            return "截取屏幕失败：\(detail)"
        }
    }
}

// MARK: - 基于 ScreenCaptureKit 的零废弃原生截屏引擎（macOS 13–27）

enum ScreenCaptureEngine {

    static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 并行捕获所有已连接显示器的原生高分帧，并收集各屏前到后窗口信息用于智能吸附。
    static func captureAllDisplays(completion: @escaping (Result<[CapturedDisplay], Error>) -> Void) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            DispatchQueue.main.async { completion(.failure(ScreenCaptureError.noDisplaysAvailable)) }
            return
        }

        // 先按显示器收集 Z-order 窗口列表（在遮罩创建前采样，保证窗口列表准确）
        let allWindows = collectOnScreenWindows(screens: screens)

        // 把 NSScreen 映射到 displayID
        var screenByID: [CGDirectDisplayID: (frame: CGRect, scale: CGFloat)] = [:]
        for screen in screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                let id = CGDirectDisplayID(num.uint32Value)
                screenByID[id] = (screen.frame, max(1.0, screen.backingScaleFactor))
            }
        }

        Task {
            do {
                let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let matched: [(SCDisplay, CGRect, CGFloat)] = shareable.displays.compactMap { display in
                    guard let info = screenByID[display.displayID] else { return nil }
                    return (display, info.frame, info.scale)
                }
                guard !matched.isEmpty else {
                    await MainActor.run { completion(.failure(ScreenCaptureError.noDisplaysAvailable)) }
                    return
                }

                // 单屏容错：某台休眠/异常副屏抓帧失败时不连累其他正常显示器
                let (results, firstError): ([CapturedDisplay], Error?) = await withTaskGroup(of: Result<CapturedDisplay, Error>.self) { group in
                    for (scDisplay, frame, scale) in matched {
                        group.addTask {
                            do {
                                let cgImage = try await captureSingleDisplay(scDisplay, frame: frame, scale: scale)
                                let displayWindows = allWindows.filter { $0.frame.intersects(frame) }
                                return .success(CapturedDisplay(
                                    displayID: scDisplay.displayID,
                                    screenFrame: frame,
                                    backingScale: scale,
                                    image: cgImage,
                                    windows: displayWindows
                                ))
                            } catch {
                                return .failure(error)
                            }
                        }
                    }
                    var collected: [CapturedDisplay] = []
                    var capturedError: Error?
                    for await item in group {
                        switch item {
                        case .success(let display):
                            collected.append(display)
                        case .failure(let err):
                            if capturedError == nil { capturedError = err }
                        }
                    }
                    return (collected, capturedError)
                }

                if !results.isEmpty {
                    await MainActor.run { completion(.success(results)) }
                } else if let firstError {
                    throw firstError
                } else {
                    await MainActor.run { completion(.failure(ScreenCaptureError.noDisplaysAvailable)) }
                }
            } catch {
                let nsErr = error as NSError
                let isUserDeclined = nsErr.domain == SCStreamErrorDomain && nsErr.code == SCStreamError.userDeclined.rawValue
                if !CGPreflightScreenCaptureAccess() || isUserDeclined {
                    await MainActor.run { completion(.failure(ScreenCaptureError.permissionDenied)) }
                } else {
                    await MainActor.run { completion(.failure(ScreenCaptureError.captureFailed(error.localizedDescription))) }
                }
            }
        }
    }

    private static func captureSingleDisplay(_ display: SCDisplay,
                                             frame: CGRect,
                                             scale: CGFloat) async throws -> CGImage {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = max(1, Int((frame.width * scale).rounded()))
        config.height = max(1, Int((frame.height * scale).rounded()))
        config.scalesToFit = false
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.displayP3

        if #available(macOS 14.0, *) {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } else {
            return try await SingleFrameSCStreamCapture.capture(filter: filter, configuration: config)
        }
    }

    /// 采集屏幕上从前到后的常规窗口边界（用于区域截图时的智能窗口吸附高亮）
    private static func collectOnScreenWindows(screens: [NSScreen]) -> [CapturedWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        // CoreGraphics 全局坐标原点在主屏左上角（y 向下），需用主屏高度换算为 AppKit 全局坐标（左下角原点）
        let primaryHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? screens.first?.frame.height
            ?? 0
        guard primaryHeight > 0 else { return [] }

        let ignoredOwners: Set<String> = [
            "Window Server", "Dock", "Wallpaper", "Control Center", "Notification Center",
            "程序坞", "墙纸", "控制中心", "通知中心", "桌面与程序坞"
        ]
        var result: [CapturedWindowInfo] = []
        result.reserveCapacity(list.count)

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 36, cgRect.height >= 36 else {
                continue
            }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
            if ignoredOwners.contains(owner) { continue }
            let title = (info[kCGWindowName as String] as? String) ?? ""

            let appKitRect = CGRect(
                x: cgRect.origin.x,
                y: primaryHeight - cgRect.origin.y - cgRect.height,
                width: cgRect.width,
                height: cgRect.height
            )
            result.append(CapturedWindowInfo(frame: appKitRect, appName: owner, title: title))
        }
        return result
    }
}

// MARK: - macOS 13 降级通道：SCStream 单帧抓取

private final class SingleFrameSCStreamCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CGImage, Error>?
    private var stream: SCStream?
    private var selfRetain: SingleFrameSCStreamCapture?
    private var finished = false

    static func capture(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        let helper = SingleFrameSCStreamCapture()
        return try await helper.run(filter: filter, configuration: configuration)
    }

    private func run(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        let queue = DispatchQueue(label: "clipstats.screencapture.frame", qos: .userInteractive)
        return try await withCheckedThrowingContinuation { cont in
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            self.lock.lock()
            self.continuation = cont
            self.stream = stream
            // 显式强持有自身直到 finish(_:) 释放，防止 -O 优化下挂起期间被 ARC 提前销毁导致永不 resume
            self.selfRetain = self
            self.lock.unlock()

            do {
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                stream.startCapture { [weak self] error in
                    if let error {
                        self?.finish(.failure(error))
                    }
                }
                // 超时保护，避免异常显示器永不回调
                queue.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    self?.finish(.failure(ScreenCaptureError.captureFailed("单帧捕获超时")))
                }
            } catch {
                self.finish(.failure(error))
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var cgImage: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cgImage)
        if status == noErr, let cgImage {
            finish(.success(cgImage))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<CGImage, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let activeStream = stream
        stream = nil
        let retainedSelf = selfRetain
        selfRetain = nil
        lock.unlock()

        activeStream?.stopCapture { _ in
            _ = activeStream
        }
        cont?.resume(with: result)
        _ = retainedSelf
    }
}
