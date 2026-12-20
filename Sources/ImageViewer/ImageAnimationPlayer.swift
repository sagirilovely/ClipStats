import Foundation
import CoreGraphics
import ImageIO

/// 动图（GIF / Animated WebP / APNG）流式播放引擎。
///
/// 不一次性解码全部帧，而是只维护前方 3 帧的环形预解缓冲，避免数百帧大图导致内存暴涨。
final class ImageAnimationPlayer {

    private let url: URL
    private let source: CGImageSource
    private let frameCount: Int
    private let delays: [TimeInterval]

    private let decodeQueue = DispatchQueue(label: "clipstats.image.anim.decode", qos: .userInitiated)
    private let bufferLock = NSLock()
    private var frameBuffer: [Int: CGImage] = [:]
    private var inFlightPrefetch = Set<Int>()

    private var timer: DispatchSourceTimer?
    private var generation: UInt64 = 0
    private(set) var currentIndex: Int = 0
    private(set) var isPlaying: Bool = false

    var onFrame: ((CGImage, Int, Int) -> Void)?

    /// 异步构造，避免数百帧动图在主线程读取每帧延迟时卡顿。
    static func createAsync(url: URL, completion: @escaping (ImageAnimationPlayer?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let player = ImageAnimationPlayer(url: url)
            DispatchQueue.main.async {
                completion(player)
            }
        }
    }

    init?(url: URL) {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }

        self.url = url
        self.source = source
        self.frameCount = count
        self.delays = (0..<count).map { Self.frameDelay(source: source, index: $0) }
    }

    deinit {
        stop()
    }

    func start() {
        guard !isPlaying else { return }
        generation &+= 1
        isPlaying = true
        showFrame(at: currentIndex, scheduleNext: true, token: generation)
    }

    func pause() {
        generation &+= 1
        isPlaying = false
        timer?.cancel()
        timer = nil
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            start()
        }
    }

    func step(delta: Int) {
        pause()
        let next = (currentIndex + delta % frameCount + frameCount) % frameCount
        currentIndex = next
        showFrame(at: next, scheduleNext: false, token: generation)
    }

    func stop() {
        pause()
        bufferLock.lock()
        frameBuffer.removeAll()
        inFlightPrefetch.removeAll()
        bufferLock.unlock()
    }

    // MARK: - 私有

    private func showFrame(at index: Int, scheduleNext: Bool, token: UInt64) {
        // 先入队当前帧解码，再预解后续帧，避免串行队列优先级反转
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let image = self.takeOrDecodeFrame(at: index)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                if let image {
                    self.onFrame?(image, index, self.frameCount)
                }
                if scheduleNext && self.isPlaying {
                    self.scheduleNextTick(after: self.delays[index], token: token)
                }
            }
        }
        prefetchAround(index)
    }

    private func scheduleNextTick(after delay: TimeInterval, token: UInt64) {
        timer?.cancel()
        let nextTimer = DispatchSource.makeTimerSource(queue: .main)
        nextTimer.schedule(deadline: .now() + delay)
        nextTimer.setEventHandler { [weak self] in
            guard let self, self.isPlaying, self.generation == token else { return }
            self.currentIndex = (self.currentIndex + 1) % self.frameCount
            self.showFrame(at: self.currentIndex, scheduleNext: true, token: token)
        }
        timer = nextTimer
        nextTimer.resume()
    }

    private func prefetchAround(_ index: Int) {
        let keepIndices = Set((0..<3).map { (index + $0) % frameCount })
        bufferLock.lock()
        for key in frameBuffer.keys where !keepIndices.contains(key) {
            frameBuffer.removeValue(forKey: key)
        }
        var toDecode: [Int] = []
        for offset in 1..<3 {
            let target = (index + offset) % frameCount
            if frameBuffer[target] == nil && !inFlightPrefetch.contains(target) {
                inFlightPrefetch.insert(target)
                toDecode.append(target)
            }
        }
        bufferLock.unlock()

        for target in toDecode {
            decodeQueue.async { [weak self] in
                guard let self else { return }
                let options: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                let img = CGImageSourceCreateImageAtIndex(self.source, target, options as CFDictionary)
                self.bufferLock.lock()
                self.inFlightPrefetch.remove(target)
                if let img, self.frameBuffer.count <= 4 {
                    self.frameBuffer[target] = img
                }
                self.bufferLock.unlock()
            }
        }
    }

    private func takeOrDecodeFrame(at index: Int) -> CGImage? {
        bufferLock.lock()
        let cached = frameBuffer.removeValue(forKey: index)
        bufferLock.unlock()
        if let cached { return cached }

        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateImageAtIndex(source, index, options as CFDictionary)
    }

    private static func frameDelay(source: CGImageSource, index: Int) -> TimeInterval {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return 0.1
        }
        if let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            if let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0 {
                return max(0.02, unclamped)
            }
            if let clamped = gif[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0 {
                return max(0.02, clamped)
            }
        }
        if let webp = props[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            if let unclamped = webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double, unclamped > 0 {
                return max(0.02, unclamped)
            }
            if let clamped = webp[kCGImagePropertyWebPDelayTime] as? Double, clamped > 0 {
                return max(0.02, clamped)
            }
        }
        if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            if let unclamped = png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double, unclamped > 0 {
                return max(0.02, unclamped)
            }
            if let clamped = png[kCGImagePropertyAPNGDelayTime] as? Double, clamped > 0 {
                return max(0.02, clamped)
            }
        }
        return 0.1
    }
}
