import Foundation
import AVFoundation

// MARK: - 数据模型

/// 用户添加的一个音乐根目录
struct MusicRoot: Identifiable, Hashable {
    var path: String
    var id: String { path }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

struct MusicTrack: Codable, Identifiable, Hashable {
    /// 标准化后的绝对路径，同时作为稳定 ID
    var id: String
    var path: String
    var title: String
    var ext: String
    var rootPath: String
    /// 相对根目录的父目录（根目录下的文件为空串，统一用 "/" 分隔）
    var folderKey: String
    var size: Int64
    var modified: Double
    /// 懒加载并缓存；nil 表示还没读过
    var duration: Double?

    var rootName: String { URL(fileURLWithPath: rootPath).lastPathComponent }

    /// 列表里展示的文件夹名（根目录用根目录名）
    var folderDisplay: String {
        folderKey.isEmpty ? rootName : folderKey
    }
}

/// 「文件夹」页签里的一行：某个目录及其直接包含的曲目
struct MusicFolder: Identifiable, Hashable {
    var id: String
    var folderKey: String
    var rootPath: String
    var rootName: String
    var tracks: [MusicTrack]

    /// 根目录那一层显示「根目录」，其余显示相对路径
    var title: String { folderKey.isEmpty ? "根目录" : folderKey }
}

/// 按根目录分组的文件夹列表，用于面板里的分区
struct MusicFolderGroup: Identifiable, Hashable {
    var id: String { rootPath }
    var rootPath: String
    var rootName: String
    var folders: [MusicFolder]
}

// MARK: - 音乐库

/// 扫描用户指定的文件夹、维护曲目缓存，并按需读取时长。
///
/// 设计要点：
/// - 扫描只做 stat 级操作（路径/大小/修改时间），不在这里读时长，否则几千首会卡几十秒；
/// - 时长在行出现时按需异步读取，读到后写入 JSON 缓存，下次启动直接复用；
/// - 所有对外状态都在主线程更新，扫描本身在后台队列完成。
///
/// `@unchecked Sendable`：可变状态只在主线程读写，后台任务只携带不可变的曲目值，
/// 完成后统一回到主线程提交，因此跨队列持有引用是安全的。
final class MusicLibrary: @unchecked Sendable {
    static let shared = MusicLibrary()

    struct ScanSummary {
        var trackCount: Int
        var skipped: Int
        var missingRoots: [String]
        var elapsed: TimeInterval
    }

    /// 系统解码器能直接播放的格式（Core Audio / AVFoundation）
    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "alac",
        "wav", "aif", "aiff", "aifc", "caf", "flac",
    ]

    /// 明明是音频、但系统没有解封装/解码器的格式：只计数提示，不入库
    static let unsupportedAudioExtensions: Set<String> = [
        "ogg", "oga", "opus", "wma", "ape", "dsf", "dff",
        "wv", "mpc", "tta", "mka", "webm",
    ]

    private struct Cache: Codable {
        var version: Int = 1
        var tracks: [MusicTrack] = []
        var lastScan: Date?
        var skipped: Int = 0
        var missingRoots: [String] = []
    }

    private(set) var tracks: [MusicTrack] = []
    private(set) var lastScan: Date?
    private(set) var skipped: Int = 0
    private(set) var missingRoots: [String] = []
    private(set) var isScanning = false

    /// 时长读完后回调（主线程）：id, 秒
    var onDurationLoaded: ((String, Double) -> Void)?

    private let cacheURL: URL
    private var durations: [String: Double] = [:]
    private var pendingDurations: Set<String> = []
    private var durationQueue: [MusicTrack] = []
    private var activeDurationLoads = 0
    private var activeStarts: [String: Date] = [:]
    private var durationWatchdog: Timer?
    private var saveWork: DispatchWorkItem?

    private let cacheQueue = DispatchQueue(label: "clipstats.music.cache", qos: .utility)
    private var cacheLoaded = false

    private static let maxConcurrentDurationLoads = 3

    private init() {
        let fileManager = FileManager.default
        let folder: URL
        if let override = ProcessInfo.processInfo.environment["CLIPSTATS_DATA_DIR"], !override.isEmpty {
            folder = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            folder = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/ClipStats", isDirectory: true)
        }
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        cacheURL = folder.appendingPathComponent("music-library.json")
    }

    // MARK: - 缓存

    /// 首次真正用到音乐库时才解码缓存，避免不开播放器也拖慢启动
    func loadCacheIfNeeded() {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        loadCache()
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        tracks = cache.tracks
        lastScan = cache.lastScan
        skipped = cache.skipped
        missingRoots = cache.missingRoots
        for track in tracks {
            if let duration = track.duration {
                durations[track.id] = duration
            }
        }
    }

    private func saveCache() {
        guard cacheLoaded else { return }
        let cache = Cache(tracks: tracks, lastScan: lastScan, skipped: skipped, missingRoots: missingRoots)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        let url = cacheURL
        // 串行队列保证「后发起的快照」一定后落盘，旧快照不会覆盖刚读到的时长
        cacheQueue.async {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 退出前同步落盘（异步写可能来不及完成）
    func saveNow() {
        // 从未打开过音乐面板时，不要用空库覆盖磁盘上已有的缓存
        guard cacheLoaded else { return }
        let cache = Cache(tracks: tracks, lastScan: lastScan, skipped: skipped, missingRoots: missingRoots)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        let url = cacheURL
        cacheQueue.sync {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveCache()
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    // MARK: - 扫描

    func scan(roots: [String], completion: @escaping (ScanSummary) -> Void) {
        guard !isScanning else { return }
        loadCacheIfNeeded()

        let normalizedRoots = Self.normalizedRoots(roots)
        guard !normalizedRoots.isEmpty else {
            tracks = []
            lastScan = nil
            skipped = 0
            missingRoots = []
            saveCache()
            completion(ScanSummary(trackCount: 0, skipped: 0, missingRoots: [], elapsed: 0))
            return
        }

        isScanning = true
        let previous = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rootOrder = Dictionary(uniqueKeysWithValues: normalizedRoots.enumerated().map { ($1, $0) })
        let started = Date()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }

            var found: [MusicTrack] = []
            var seen = Set<String>()
            var skippedCount = 0
            var missing: [String] = []

            let keys: [URLResourceKey] = [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                .fileSizeKey, .contentModificationDateKey,
            ]

            for rootPath in normalizedRoots {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDirectory),
                      isDirectory.boolValue,
                      FileManager.default.isReadableFile(atPath: rootPath) else {
                    missing.append(rootPath)
                    continue
                }

                let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
                guard let enumerator = FileManager.default.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, _ in true }
                ) else {
                    missing.append(rootPath)
                    continue
                }

                for case let url as URL in enumerator {
                    let ext = url.pathExtension.lowercased()
                    guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                    if values.isSymbolicLink == true { continue }
                    guard values.isRegularFile == true else { continue }

                    guard Self.supportedExtensions.contains(ext) else {
                        if Self.unsupportedAudioExtensions.contains(ext) {
                            skippedCount += 1
                        }
                        continue
                    }

                    let path = url.path
                    guard !seen.contains(path) else { continue }
                    let size = Int64(values.fileSize ?? 0)
                    guard size > 0 else { continue }
                    seen.insert(path)

                    let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                    var duration = previous[path]?.duration
                    // 文件被替换过就丢掉旧时长，等行出现时重新读
                    if let old = previous[path],
                       old.size != size || abs(old.modified - modified) > 0.001 {
                        duration = nil
                    }

                    found.append(MusicTrack(
                        id: path,
                        path: path,
                        title: url.deletingPathExtension().lastPathComponent,
                        ext: ext,
                        rootPath: rootPath,
                        folderKey: Self.relativeFolder(for: url, root: rootURL),
                        size: size,
                        modified: modified,
                        duration: duration
                    ))
                }
            }

            found.sort { lhs, rhs in
                let leftOrder = rootOrder[lhs.rootPath] ?? 0
                let rightOrder = rootOrder[rhs.rootPath] ?? 0
                if leftOrder != rightOrder { return leftOrder < rightOrder }
                let leftKey = lhs.folderKey.isEmpty ? lhs.title : lhs.folderKey + "/" + lhs.title
                let rightKey = rhs.folderKey.isEmpty ? rhs.title : rhs.folderKey + "/" + rhs.title
                return Self.naturalLess(leftKey, rightKey)
            }

            let elapsed = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                // 扫描期间可能刚读到某些曲目的时长（不在开始时的 previous 快照里）：
                // 文件 size/mtime 没变就把它合并回来，避免一次重扫把时长全丢掉
                var merged = found
                for index in merged.indices {
                    let track = merged[index]
                    guard let old = previous[track.id],
                          let live = self.durations[track.id],
                          old.size == track.size,
                          abs(old.modified - track.modified) < 0.001 else { continue }
                    merged[index].duration = live
                }

                self.isScanning = false
                self.tracks = merged
                self.lastScan = Date()
                self.skipped = skippedCount
                self.missingRoots = missing
                self.durations = Dictionary(merged.compactMap { track in
                    track.duration.map { (track.id, $0) }
                }, uniquingKeysWith: { first, _ in first })
                self.saveCache()

                if ProcessInfo.processInfo.environment["CLIPSTATS_DIAG"] == "1" {
                    NSLog("%@", "DIAG music scan roots=\(normalizedRoots.count) tracks=\(found.count) skipped=\(skippedCount) missing=\(missing.count) elapsed=\(String(format: "%.2f", elapsed))s")
                }

                completion(ScanSummary(
                    trackCount: merged.count,
                    skipped: skippedCount,
                    missingRoots: missing,
                    elapsed: elapsed
                ))
            }
        }
    }

    /// 清空缓存（用户移除全部文件夹时）
    func clear() {
        cacheLoaded = true
        tracks = []
        lastScan = nil
        skipped = 0
        missingRoots = []
        durations = [:]
        pendingDurations = []
        durationQueue = []
        activeDurationLoads = 0
        activeStarts = [:]
        durationWatchdog?.invalidate()
        durationWatchdog = nil
        saveCache()
    }

    // MARK: - 查询

    func visibleTracks(roots: [String]) -> [MusicTrack] {
        loadCacheIfNeeded()
        let allowed = Set(Self.normalizedRoots(roots))
        guard !allowed.isEmpty else { return [] }
        return tracks.filter { allowed.contains($0.rootPath) }
    }

    /// 按根目录分组，再按「直接包含曲目的目录」分组
    func folderGroups(roots: [String]) -> [MusicFolderGroup] {
        loadCacheIfNeeded()
        let normalized = Self.normalizedRoots(roots)
        guard !normalized.isEmpty else { return [] }

        var byRoot: [String: [MusicTrack]] = [:]
        for track in tracks {
            byRoot[track.rootPath, default: []].append(track)
        }

        return normalized.compactMap { rootPath in
            guard let rootTracks = byRoot[rootPath], !rootTracks.isEmpty else { return nil }
            let rootName = URL(fileURLWithPath: rootPath).lastPathComponent

            var byFolder: [String: [MusicTrack]] = [:]
            for track in rootTracks {
                byFolder[track.folderKey, default: []].append(track)
            }

            let folders = byFolder.map { folderKey, folderTracks in
                MusicFolder(
                    id: rootPath + "\u{1F}" + folderKey,
                    folderKey: folderKey,
                    rootPath: rootPath,
                    rootName: rootName,
                    tracks: folderTracks
                )
            }.sorted { lhs, rhs in
                // 根目录直接包含的曲目永远排在最前
                if lhs.folderKey.isEmpty != rhs.folderKey.isEmpty {
                    return lhs.folderKey.isEmpty
                }
                return Self.naturalLess(lhs.folderKey, rhs.folderKey)
            }

            return MusicFolderGroup(
                rootPath: rootPath,
                rootName: rootName,
                folders: folders
            )
        }
    }

    func duration(for id: String) -> Double? {
        loadCacheIfNeeded()
        return durations[id]
    }

    /// 播放器已经拿到时长时回写，避免同一首还要再解析一次
    func setDuration(_ seconds: Double, for id: String) {
        loadCacheIfNeeded()
        guard seconds.isFinite, seconds > 0, durations[id] == nil else { return }
        durations[id] = seconds
        if let index = tracks.firstIndex(where: { $0.id == id }) {
            tracks[index].duration = seconds
        }
        scheduleSave()
    }

    // MARK: - 时长懒加载

    /// 行出现时调用；同一首不会重复排队，读到后会通过 onDurationLoaded 通知
    func requestDuration(for track: MusicTrack) {
        loadCacheIfNeeded()
        guard durations[track.id] == nil else { return }
        if let duration = track.duration {
            durations[track.id] = duration
            return
        }
        guard !pendingDurations.contains(track.id) else { return }
        pendingDurations.insert(track.id)
        durationQueue.append(track)
        pumpDurationQueue()
    }

    private func pumpDurationQueue() {
        guard !durationQueue.isEmpty else {
            stopDurationWatchdogIfIdle()
            return
        }
        startDurationWatchdog()
        while activeDurationLoads < Self.maxConcurrentDurationLoads,
              !durationQueue.isEmpty {
            let track = durationQueue.removeFirst()
            activeDurationLoads += 1
            activeStarts[track.id] = Date()
            loadDuration(for: track)
        }
    }

    private func loadDuration(for track: MusicTrack) {
        let url = URL(fileURLWithPath: track.path)
        Task.detached(priority: .utility) { [weak self] in
            let asset = AVURLAsset(url: url)
            var seconds: Double?
            if let duration = try? await asset.load(.duration) {
                let value = duration.seconds
                if value.isFinite, value > 0 {
                    seconds = value
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                // 看门狗已经回收过的任务：晚到的结果直接丢弃，避免并发计数错乱
                guard self.activeStarts.removeValue(forKey: track.id) != nil else { return }
                self.activeDurationLoads = max(0, self.activeDurationLoads - 1)
                self.pendingDurations.remove(track.id)
                if let seconds {
                    self.durations[track.id] = seconds
                    if let index = self.tracks.firstIndex(where: { $0.id == track.id }) {
                        self.tracks[index].duration = seconds
                    }
                    self.onDurationLoaded?(track.id, seconds)
                    self.scheduleSave()
                }
                self.pumpDurationQueue()
                self.stopDurationWatchdogIfIdle()
            }
        }
    }

    // MARK: - 时长看门狗

    /// 网络卷 / iCloud 占位文件可能让 AVAsset 的时长读取长时间不返回；
    /// 超时后主动释放并发槽位，否则 3 个卡住的任务会让后续所有行永远停在 "--:--"。
    private func startDurationWatchdog() {
        guard durationWatchdog == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.reapStalledDurationLoads()
        }
        RunLoop.main.add(timer, forMode: .common)
        durationWatchdog = timer
    }

    private func stopDurationWatchdogIfIdle() {
        guard activeStarts.isEmpty, durationQueue.isEmpty else { return }
        durationWatchdog?.invalidate()
        durationWatchdog = nil
    }

    private func reapStalledDurationLoads() {
        let now = Date()
        let stalled = activeStarts
            .filter { now.timeIntervalSince($0.value) > 15 }
            .map(\.key)
        guard !stalled.isEmpty else {
            stopDurationWatchdogIfIdle()
            return
        }
        for id in stalled {
            activeStarts.removeValue(forKey: id)
            pendingDurations.remove(id)
            activeDurationLoads = max(0, activeDurationLoads - 1)
        }
        pumpDurationQueue()
        stopDurationWatchdogIfIdle()
    }

    // MARK: - 工具

    static func normalizedRoots(_ roots: [String]) -> [String] {
        var seen = Set<String>()
        return roots.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            // 与设置层保持一致：解析符号链接后再比较，/tmp 与 /private/tmp 不会重复入堆
            let path = PathCanonical.resolve(trimmed)
            guard !path.isEmpty, !seen.contains(path) else { return nil }
            seen.insert(path)
            return path
        }
    }

    private static func relativeFolder(for url: URL, root: URL) -> String {
        let rootComponents = root.pathComponents
        let folderComponents = url.deletingLastPathComponent().pathComponents
        guard folderComponents.count >= rootComponents.count,
              Array(folderComponents.prefix(rootComponents.count)) == rootComponents else {
            return ""
        }
        return folderComponents.dropFirst(rootComponents.count).joined(separator: "/")
    }

    static func naturalLess(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}
