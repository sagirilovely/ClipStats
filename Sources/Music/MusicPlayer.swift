import Foundation
import AVFoundation

/// 本地音乐播放器：AVPlayer 单曲播放 + 顺序队列。
///
/// 只负责「播放」这一件事：扫描/文件夹分类在 MusicLibrary，面板状态在 MusicPanelModel。
/// 常驻单例由 AppDelegate 持有，绝不能放进 SwiftUI View——面板收起时播放必须继续。
final class MusicPlayer {
    private(set) var current: MusicTrack?
    private(set) var queue: [MusicTrack] = []
    private(set) var queueIndex: Int = 0
    private(set) var isPlaying = false
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0
    /// 当前 item 解码失败：再点播放时重试同一首，而不是对着坏 item 假装播放
    private(set) var loadFailed = false

    /// 播放 / 暂停 / 切歌 / 结束 / 失败后回调（主线程）
    var onStateChange: (() -> Void)?
    /// 进度更新：已播放秒数、总时长（主线程，0.5 秒一次）
    var onTimeChange: ((Double, Double) -> Void)?
    /// 当前曲目变化（主线程）
    var onTrackChange: ((MusicTrack?) -> Void)?
    /// 待播放队列变化（主线程）：加入、移除、清空时触发
    var onQueueChange: (() -> Void)?
    /// 播放失败提示（主线程）
    var onError: ((String) -> Void)?

    /// 当前曲目之后的曲目：面板的「待播放」列表直接用这个顺序
    var upNext: [MusicTrack] {
        guard !queue.isEmpty else { return [] }
        let start = current == nil ? 0 : min(queueIndex + 1, queue.count)
        guard start < queue.count else { return [] }
        return Array(queue[start...])
    }

    /// 没有当前曲目时，待播放列表也可以直接开始播放
    var canStartPlayback: Bool { current != nil || !queue.isEmpty }

    var volume: Double = 0.7 {
        didSet {
            player.volume = Float(min(max(volume, 0), 1))
        }
    }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?

    init() {
        player.volume = Float(min(max(volume, 0), 1))
        player.actionAtItemEnd = .pause

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            self?.tick(time)
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.advance(by: 1, autoplay: true)
        }

        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.isPlaying = false
            self.loadFailed = true
            let detail = item.error?.localizedDescription ?? "未知错误"
            self.onError?("无法播放「\(self.current?.title ?? "")」：\(detail)")
            self.onStateChange?()
        }
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
        }
        statusObservation?.invalidate()
    }

    // MARK: - 播放

    /// 在给定列表里播放某一首；列表同时作为后续的上一首 / 下一首队列
    func play(_ track: MusicTrack, in tracks: [MusicTrack]) {
        let resolved = tracks.isEmpty ? [track] : tracks
        if let index = resolved.firstIndex(where: { $0.id == track.id }) {
            queue = resolved
            queueIndex = index
        } else {
            queue = [track]
            queueIndex = 0
        }
        startItem(track, autoplay: true)
    }

    func toggle() {
        guard let current else {
            // 还没播过东西，但用户已经用 + 攒了一个待播放列表：从第一首开始
            guard let first = queue.first else { return }
            queueIndex = 0
            startItem(first, autoplay: true)
            return
        }
        // 坏文件 / 文件被替换：重试加载，而不是对失败的 item 调用 play()
        if loadFailed {
            startItem(current, autoplay: true)
            return
        }
        guard player.currentItem != nil else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            // 播完停在同一首时，再点播放从头开始
            if duration > 0, elapsed >= duration - 0.5 {
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                elapsed = 0
            }
            player.play()
            isPlaying = true
        }
        onStateChange?()
    }

    func next() {
        advance(by: 1, autoplay: isPlaying)
    }

    func previous() {
        // 第一首再点上一首：从头重播，而不是跳到队尾
        if queueIndex == 0 {
            seek(to: 0)
            return
        }
        advance(by: -1, autoplay: isPlaying)
    }

    // MARK: - 待播放

    /// 插入到当前曲目后面（即下一首）。已经在本队列里的曲目会移动过来，而不是重复一份。
    @discardableResult
    func enqueueNext(_ track: MusicTrack) -> Bool {
        guard current?.id != track.id else { return false }

        var newQueue = queue
        var newIndex = queueIndex

        if let existing = newQueue.firstIndex(where: { $0.id == track.id }) {
            newQueue.remove(at: existing)
            if current != nil, existing <= newIndex {
                newIndex -= 1
            }
        }

        let insertAt: Int
        if current == nil {
            // 还没有当前曲目时，按用户添加的先后顺序累积
            insertAt = newQueue.count
            newIndex = -1
        } else {
            insertAt = min(max(newIndex + 1, 0), newQueue.count)
        }
        newQueue.insert(track, at: insertAt)

        queue = newQueue
        queueIndex = newIndex
        onQueueChange?()
        return true
    }

    /// 只允许移除当前曲目之后的曲目，正在播放的这一首不动
    func removeUpNext(_ track: MusicTrack) {
        guard let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
        guard current == nil || index > queueIndex else { return }
        queue.remove(at: index)
        onQueueChange?()
    }

    /// 清空当前曲目之后的所有曲目
    func clearUpNext() {
        let start = current == nil ? 0 : min(queueIndex + 1, queue.count)
        guard start < queue.count else { return }
        queue.removeSubrange(start...)
        onQueueChange?()
    }

    /// 从「待播放」列表直接点某一首：跳到它，前面的曲目留在历史里
    func playUpNext(_ track: MusicTrack) {
        guard let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
        guard current == nil || index > queueIndex else { return }
        queueIndex = index
        startItem(track, autoplay: true)
    }

    func seek(to seconds: Double) {
        guard let item = player.currentItem else { return }
        let itemDuration = item.duration.seconds
        let limit = (itemDuration.isFinite && itemDuration > 0) ? itemDuration : max(duration, 0)
        let target = max(0, min(seconds, limit))
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        elapsed = target
        onTimeChange?(elapsed, duration)
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation?.invalidate()
        statusObservation = nil
        current = nil
        queue = []
        queueIndex = 0
        isPlaying = false
        loadFailed = false
        elapsed = 0
        duration = 0
        onTrackChange?(nil)
        onQueueChange?()
        onTimeChange?(0, 0)
        onStateChange?()
    }

    // MARK: - 内部

    private func startItem(_ track: MusicTrack, autoplay: Bool) {
        // 先把当前曲目切过去：即使文件丢失，面板也能显示是哪一首失败了
        current = track
        loadFailed = false
        elapsed = 0
        duration = track.duration ?? 0
        onTrackChange?(track)
        onTimeChange?(0, duration)

        guard FileManager.default.fileExists(atPath: track.path) else {
            // 旧曲目可能还在播：先把播放器停掉，避免 UI 显示新曲名但耳朵里是上一首
            player.pause()
            player.replaceCurrentItem(with: nil)
            statusObservation?.invalidate()
            statusObservation = nil
            isPlaying = false
            loadFailed = true
            elapsed = 0
            duration = 0
            onError?("文件不存在：\(track.title)")
            onTimeChange?(0, 0)
            onStateChange?()
            return
        }

        let item = AVPlayerItem(url: URL(fileURLWithPath: track.path))
        observeStatus(of: item)
        player.replaceCurrentItem(with: item)

        if autoplay {
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        onStateChange?()
    }

    private func observeStatus(of item: AVPlayerItem) {
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, item === self.player.currentItem else { return }
                switch item.status {
                case .readyToPlay:
                    self.loadFailed = false
                    let seconds = item.duration.seconds
                    if seconds.isFinite, seconds > 0 {
                        self.duration = seconds
                        self.onTimeChange?(self.elapsed, seconds)
                    }
                    self.onStateChange?()
                case .failed:
                    self.isPlaying = false
                    self.loadFailed = true
                    let detail = item.error?.localizedDescription ?? "未知错误"
                    self.onError?("无法播放「\(self.current?.title ?? "")」：\(detail)")
                    self.onStateChange?()
                default:
                    break
                }
            }
        }
    }

    private func tick(_ time: CMTime) {
        guard let item = player.currentItem else { return }
        let seconds = time.seconds
        if seconds.isFinite, seconds >= 0 {
            elapsed = seconds
        }
        let itemDuration = item.duration.seconds
        if itemDuration.isFinite, itemDuration > 0 {
            duration = itemDuration
        }
        // KVO 偶尔会错过「打开文件即就绪」的情况，这里兜底一次
        if duration <= 0, item.status == .readyToPlay {
            let readyDuration = item.duration.seconds
            if readyDuration.isFinite, readyDuration > 0 {
                duration = readyDuration
            }
        }
        onTimeChange?(elapsed, duration)
    }

    /// 顺序播放到队尾就停下；不循环、不随机（P0 范围）
    private func advance(by delta: Int, autoplay: Bool) {
        guard !queue.isEmpty else {
            isPlaying = false
            player.pause()
            onStateChange?()
            return
        }

        let target = queueIndex + delta
        guard target >= 0, target < queue.count else {
            player.pause()
            isPlaying = false
            onStateChange?()
            return
        }

        queueIndex = target
        startItem(queue[target], autoplay: autoplay)
    }
}
