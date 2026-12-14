import AppKit
import Combine
import Foundation

/// 文件夹列表的扁平行：根目录小标题 + 文件夹行，供 LazyVStack 逐行懒加载。
/// 如果按「根目录分组」嵌套 VStack，一个根目录下几百个文件夹会被一次性构建，首帧明显卡顿。
struct MusicFolderListRow: Identifiable {
    enum Kind {
        case root(path: String, name: String)
        case folder(MusicFolder)
    }

    var id: String
    var kind: Kind
}

/// 音乐面板的视图状态：浏览模式、文件夹/曲目列表、播放进度、音量与错误提示。
///
/// 扫描与播放分别由 MusicLibrary / MusicPlayer 负责，这里只做编排，
/// 保证面板收起、重开时播放状态不丢。
final class MusicPanelModel: ObservableObject {
    enum BrowseMode: String, CaseIterable, Identifiable {
        case folders = "文件夹"
        case all = "全部"
        case queue = "待播放"
        case lyrics = "歌词"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .folders: return "folder"
            case .all: return "music.note.list"
            case .queue: return "list.bullet"
            case .lyrics: return "text.quote"
            }
        }
    }

    // 浏览
    @Published var mode: BrowseMode = .folders
    @Published var searchText: String = "" {
        didSet { scheduleSearch() }
    }
    @Published private(set) var searchResults: [MusicTrack] = []
    @Published private(set) var rootPaths: [String] = []
    /// 每次播放/切页时自增，让搜索框主动失焦（否则空格、方向键会一直被输入框吃掉）
    @Published private(set) var defocusToken: Int = 0 {
        didSet {
            // FocusState 之外再兜一层：直接把 field editor 的焦点还回去
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }
    @Published var folderGroups: [MusicFolderGroup] = []
    @Published var folderRows: [MusicFolderListRow] = []
    @Published var allTracks: [MusicTrack] = []
    @Published var selectedFolder: MusicFolder?
    @Published var isScanning = false
    @Published var summaryText = ""
    @Published var errorText: String?

    // 播放
    @Published var currentTrack: MusicTrack?
    @Published var isPlaying = false
    @Published var elapsed: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Double = 0.7
    @Published var panelHeight: CGFloat = 520
    /// 当前曲目之后的播放顺序（面板「待播放」列表）
    @Published private(set) var upNext: [MusicTrack] = []
    /// 刚加入待播放的曲目：对应行的 + 短暂变成对勾
    @Published private(set) var recentlyQueuedTrackID: String?
    /// 当前曲目的 LRC 歌词；nil 表示还没读、没有同名文件或文件为空
    @Published private(set) var lyrics: MusicLyrics?
    @Published private(set) var lyricsLoading = false

    // 悬停 / 拖动进度
    @Published var hoveredTrackID: String?
    @Published var hoveredFolderID: String?
    @Published var isScrubbing = false
    @Published var scrubProgress: Double = 0

    /// 时长懒加载结果（track.id -> 秒）
    @Published var durations: [String: Double] = [:]

    var onPlaybackStateChange: ((Bool) -> Void)?
    var onRequestClose: (() -> Void)?
    /// NSOpenPanel 关闭后把焦点还给播放器面板
    var onPickerDismissed: (() -> Void)?

    private let store: SettingsStore
    private let player: MusicPlayer
    private let library: MusicLibrary
    private let lyricsLibrary: LyricsLibrary
    private var volumeSaveWork: DispatchWorkItem?
    private var searchWork: DispatchWorkItem?
    private var queueFlashWork: DispatchWorkItem?
    private var lastDefocusAt = Date.distantPast
    /// 扫描进行中又添加/重扫时，等这一轮结束再补一次，避免新文件夹被漏掉
    private var pendingScan = false
    /// 选文件夹的 NSOpenPanel 期间不要因失焦收起面板
    private(set) var isPresentingPicker = false
    /// 切歌时丢弃上一首迟到的歌词读取结果
    private var lyricsToken = 0

    private static let staleScanInterval: TimeInterval = 10 * 60

    init(store: SettingsStore = .shared,
         player: MusicPlayer,
         library: MusicLibrary = .shared,
         lyricsLibrary: LyricsLibrary = .shared) {
        self.store = store
        self.player = player
        self.library = library
        self.lyricsLibrary = lyricsLibrary
        self.volume = min(max(store.settings.musicVolume, 0), 1)
        self.panelHeight = CGFloat(store.settings.musicPanelHeight)
        player.volume = volume
        bindPlayer()
        library.onDurationLoaded = { [weak self] id, seconds in
            self?.durations[id] = seconds
        }
    }

    private func bindPlayer() {
        player.onTrackChange = { [weak self] track in
            guard let self else { return }
            self.currentTrack = track
            self.elapsed = 0
            self.duration = self.player.duration
            self.refreshUpNext()
            self.loadLyrics(for: track)
            if let track {
                self.library.requestDuration(for: track)
            }
        }
        player.onStateChange = { [weak self] in
            guard let self else { return }
            self.currentTrack = self.player.current
            self.isPlaying = self.player.isPlaying
            if self.player.duration > 0 {
                self.duration = self.player.duration
            }
            self.onPlaybackStateChange?(self.isPlaying)
        }
        player.onTimeChange = { [weak self] elapsed, duration in
            guard let self else { return }
            if !self.isScrubbing {
                self.elapsed = elapsed
            }
            if duration > 0 {
                self.duration = duration
                if let id = self.currentTrack?.id {
                    if self.durations[id] != duration {
                        self.durations[id] = duration
                    }
                    self.library.setDuration(duration, for: id)
                }
            }
        }
        player.onQueueChange = { [weak self] in
            self?.refreshUpNext()
        }
        player.onError = { [weak self] message in
            self?.errorText = message
        }
    }

    private func refreshUpNext() {
        upNext = player.upNext
    }

    private func loadLyrics(for track: MusicTrack?, force: Bool = false) {
        lyricsToken += 1
        let token = lyricsToken

        guard let track else {
            lyrics = nil
            lyricsLoading = false
            return
        }

        lyrics = nil
        lyricsLoading = true
        let completion: (MusicLyrics?) -> Void = { [weak self] loaded in
            guard let self else { return }
            guard self.lyricsToken == token, self.currentTrack?.id == track.id else { return }
            self.lyrics = loaded
            self.lyricsLoading = false
        }
        if force {
            lyricsLibrary.reload(for: track, completion: completion)
        } else {
            lyricsLibrary.load(for: track, completion: completion)
        }
    }

    /// 用户手动修改 / 新增 LRC 后，菜单或空状态里可重新读取一次
    func reloadLyrics() {
        guard let track = currentTrack else { return }
        loadLyrics(for: track, force: true)
    }

    // MARK: - 展示与刷新

    var roots: [String] { rootPaths }

    var isMultiRoot: Bool { rootPaths.count > 1 }

    var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasLibrary: Bool { !roots.isEmpty }

    /// 面板每次打开时调用：同步设置、载入缓存，必要时在后台刷新一次
    func prepareForPresentation() {
        if volumeSaveWork == nil {
            volume = min(max(store.settings.musicVolume, 0), 1)
            player.volume = volume
        }
        panelHeight = CGFloat(store.settings.musicPanelHeight)
        errorText = nil
        if !searchText.isEmpty {
            searchText = ""
        }
        defocusToken += 1
        library.loadCacheIfNeeded()
        reloadFromLibrary()
        refreshUpNext()

        guard !roots.isEmpty else { return }
        let stale = library.lastScan.map { Date().timeIntervalSince($0) > Self.staleScanInterval } ?? true
        if allTracks.isEmpty || stale {
            scan()
        }
    }

    func reloadFromLibrary() {
        rootPaths = MusicLibrary.normalizedRoots(store.settings.musicFolders)
        folderGroups = library.folderGroups(roots: roots)
        folderRows = folderGroups.flatMap { group -> [MusicFolderListRow] in
            var rows = [MusicFolderListRow(
                id: "root\u{1F}" + group.rootPath,
                kind: .root(path: group.rootPath, name: group.rootName)
            )]
            rows.append(contentsOf: group.folders.map {
                MusicFolderListRow(id: $0.id, kind: .folder($0))
            })
            return rows
        }
        allTracks = library.visibleTracks(roots: roots)

        // 时长以 MusicLibrary 的当前值为准：扫描时文件被替换过（size/mtime 变化）会主动失效，
        // 同时保留本次会话里刚懒加载到的时长，一次赋值避免逐条 objectWillChange。
        var latestDurations: [String: Double] = [:]
        for track in allTracks {
            if let seconds = library.duration(for: track.id) ?? track.duration {
                latestDurations[track.id] = seconds
            }
        }
        durations = latestDurations

        if isSearching {
            applySearchImmediately()
        }

        if let selected = selectedFolder {
            selectedFolder = folderGroups
                .flatMap(\.folders)
                .first(where: { $0.id == selected.id })
        }

        updateSummary()
    }

    private func updateSummary() {
        if isScanning {
            summaryText = "正在扫描…"
            return
        }
        guard !roots.isEmpty else {
            summaryText = ""
            return
        }
        if !library.missingRoots.isEmpty {
            summaryText = "\(allTracks.count) 首 · \(library.missingRoots.count) 个文件夹不可用"
        } else if library.skipped > 0 {
            summaryText = "\(allTracks.count) 首 · 跳过 \(library.skipped) 个不支持的文件"
        } else {
            summaryText = "\(allTracks.count) 首 · \(roots.count) 个文件夹"
        }
    }

    // MARK: - 扫描与文件夹

    func scan() {
        guard !isScanning else {
            pendingScan = true
            return
        }
        let roots = self.roots
        guard !roots.isEmpty else {
            pendingScan = false
            library.clear()
            reloadFromLibrary()
            return
        }

        isScanning = true
        errorText = nil
        updateSummary()

        library.scan(roots: roots) { [weak self] summary in
            guard let self else { return }
            self.isScanning = false
            self.reloadFromLibrary()
            if summary.trackCount == 0, summary.missingRoots.isEmpty {
                self.errorText = "没有找到可播放的音乐，支持 MP3 / M4A / AAC / ALAC / WAV / AIFF / CAF / FLAC"
            }
            if self.pendingScan {
                self.pendingScan = false
                self.scan()
            }
        }
    }

    func rescan() {
        scan()
    }

    func addFolders() {
        NSApp.activate(ignoringOtherApps: true)
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.canCreateDirectories = false
        picker.prompt = "添加"
        picker.message = "选择包含音乐的文件夹"
        // 浮窗是 .popUpMenu 层级，选择器必须抬到它上面，否则会被面板盖住
        picker.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        isPresentingPicker = true
        defer {
            isPresentingPicker = false
            onPickerDismissed?()
        }
        guard picker.runModal() == .OK else { return }

        let paths = picker.urls.map { PathCanonical.resolve($0.path) }
        guard !paths.isEmpty else { return }

        var addedCount = 0
        store.set { settings in
            for path in paths {
                // 已存在，或位于某个已有根目录内部：重复选择没有意义
                if settings.musicFolders.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                    continue
                }
                // 新目录本身包含已有根目录：用父目录替换，避免同一批曲目被枚举两遍
                settings.musicFolders.removeAll { $0.hasPrefix(path + "/") }
                settings.musicFolders.append(path)
                addedCount += 1
            }
        }

        guard addedCount > 0 else {
            errorText = "所选文件夹已经在音乐库中"
            return
        }

        mode = .folders
        selectedFolder = nil
        searchText = ""
        reloadFromLibrary()
        scan()
    }

    func removeFolder(_ path: String) {
        store.set { settings in
            settings.musicFolders.removeAll { $0 == path }
        }
        if MusicLibrary.normalizedRoots(store.settings.musicFolders).isEmpty {
            library.clear()
        }
        reloadFromLibrary()
        if !roots.isEmpty {
            // 同步清掉缓存里属于被移除根目录的曲目
            scan()
        }
    }

    func openFolder(_ folder: MusicFolder) {
        mode = .folders
        selectedFolder = folder
        searchText = ""
        defocusToken += 1
    }

    func goBack() {
        selectedFolder = nil
        defocusToken += 1
    }

    func selectMode(_ newMode: BrowseMode) {
        mode = newMode
        selectedFolder = nil
        searchText = ""
        defocusToken += 1
    }

    // MARK: - 播放控制

    func play(_ track: MusicTrack) {
        errorText = nil
        defocusToken += 1
        let queue: [MusicTrack]
        if isSearching {
            queue = searchResults
        } else if let folder = selectedFolder {
            queue = folder.tracks
        } else {
            queue = allTracks
        }
        player.play(track, in: queue.isEmpty ? [track] : queue)
    }

    func playFirstTrack() {
        guard let track = allTracks.first else { return }
        mode = .all
        selectedFolder = nil
        play(track)
    }

    var canStartPlayback: Bool { player.canStartPlayback }

    /// 把曲目插到当前播放的下一首；队列为空时按添加顺序累积
    func enqueue(_ track: MusicTrack) {
        errorText = nil
        defocusToken += 1
        guard player.enqueueNext(track) else { return }

        recentlyQueuedTrackID = track.id
        queueFlashWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.recentlyQueuedTrackID = nil
        }
        queueFlashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func removeFromQueue(_ track: MusicTrack) {
        player.removeUpNext(track)
    }

    func clearQueue() {
        player.clearUpNext()
    }

    func playQueueTrack(_ track: MusicTrack) {
        errorText = nil
        defocusToken += 1
        player.playUpNext(track)
    }

    /// 拖动音量时 onBegin 会被高频调用，这里做一次短去抖，避免每帧都重设 first responder
    func defocusSearch() {
        let now = Date()
        guard now.timeIntervalSince(lastDefocusAt) > 0.4 else { return }
        lastDefocusAt = now
        defocusToken += 1
    }

    func togglePlay() {
        errorText = nil
        defocusToken += 1
        player.toggle()
    }

    func next() {
        defocusToken += 1
        player.next()
    }

    func previous() {
        defocusToken += 1
        player.previous()
    }

    func seek(to seconds: Double) {
        player.seek(to: seconds)
    }

    func seek(by delta: Double) {
        guard currentTrack != nil else { return }
        seek(to: elapsed + delta)
    }

    func beginScrub() {
        guard duration > 0 else { return }
        // 拖动过程中会被反复调用：只在第一次进入拖动时对齐当前进度
        guard !isScrubbing else { return }
        defocusToken += 1
        isScrubbing = true
        scrubProgress = progressValue
    }

    func updateScrub(_ progress: Double) {
        scrubProgress = min(max(progress, 0), 1)
    }

    func endScrub() {
        guard duration > 0 else {
            isScrubbing = false
            return
        }
        let target = scrubProgress * duration
        isScrubbing = false
        player.seek(to: target)
    }

    var progressValue: Double {
        if isScrubbing { return min(max(scrubProgress, 0), 1) }
        guard duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    var displayElapsed: Double {
        isScrubbing ? scrubProgress * duration : elapsed
    }

    func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        volume = clamped
        player.volume = clamped

        // 拖动过程中不要每条事件都写 UserDefaults / 触发全局设置应用
        volumeSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.volumeSaveWork = nil
            self.store.set { $0.musicVolume = clamped }
        }
        volumeSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func scheduleSearch() {
        searchWork?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.applySearchImmediately()
        }
        searchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func applySearchImmediately() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }
        searchResults = allTracks.filter { track in
            track.title.localizedCaseInsensitiveContains(query)
                || track.folderDisplay.localizedCaseInsensitiveContains(query)
        }
    }

    /// 把拖动中的音量立即落盘（面板收起 / 退出时调用）
    func flushVolume() {
        guard volumeSaveWork != nil else { return }
        volumeSaveWork?.cancel()
        volumeSaveWork = nil
        store.set { $0.musicVolume = volume }
    }

    func clearHover() {
        hoveredTrackID = nil
        hoveredFolderID = nil
    }

    // MARK: - 行辅助

    func durationText(for track: MusicTrack) -> String {
        if let seconds = durations[track.id] ?? track.duration {
            return Fmt.duration(seconds)
        }
        return "--:--"
    }

    func requestDurationIfNeeded(for track: MusicTrack) {
        guard durations[track.id] == nil else { return }
        library.requestDuration(for: track)
    }

    func setHoveredTrack(_ id: String?) {
        hoveredTrackID = id
    }

    func setHoveredFolder(_ id: String?) {
        hoveredFolderID = id
    }

    func clearError() {
        errorText = nil
    }

    func close() {
        onRequestClose?()
    }

    var elapsedText: String { Fmt.duration(displayElapsed) }
    var durationText: String { duration > 0 ? Fmt.duration(duration) : "--:--" }
}
