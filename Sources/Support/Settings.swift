import Foundation
import Combine

// MARK: - 状态栏模块

enum SegmentKind: String, CaseIterable, Codable, Identifiable, Hashable {
    case cpu, gpu, memory, thermal, network, clipboard, music

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU 占用"
        case .gpu: return "GPU 占用"
        case .memory: return "内存"
        case .thermal: return "温度"
        case .network: return "网速"
        case .clipboard: return "剪贴板"
        case .music: return "音乐"
        }
    }

    var symbolName: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "cpu.fill"
        case .memory: return "memorychip"
        case .thermal: return "thermometer.medium"
        case .network: return "network"
        case .clipboard: return "doc.on.clipboard"
        case .music: return "music.note"
        }
    }

    /// 文字标签模式下显示的名字
    var textLabel: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "内存"
        case .thermal: return "温度"
        case .network: return "网速"
        case .clipboard: return "剪贴板"
        case .music: return "音乐"
        }
    }

    var detail: String {
        switch self {
        case .cpu: return "处理器占用，可附带温度"
        case .gpu: return "图形处理器占用"
        case .memory: return "物理内存占用"
        case .thermal: return "CPU / GPU 温度"
        case .network: return "实时下载 / 上传速度"
        case .clipboard: return "打开剪贴板历史"
        case .music: return "打开本地音乐播放器"
        }
    }
}

enum SegmentLabelMode: String, Codable, CaseIterable, Identifiable {
    case symbol = "图标"
    case text = "文字"
    case none = "无"
    var id: String { rawValue }
}

struct SegmentConfig: Codable, Identifiable, Hashable {
    var kind: SegmentKind
    var enabled: Bool = true
    var showText: Bool = true
    /// 数值前的标识：SF Symbol 图标 / 文字标签 / 不显示
    var labelMode: SegmentLabelMode = .symbol

    var id: String { kind.rawValue }

    init(kind: SegmentKind, enabled: Bool = true, showText: Bool = true,
         labelMode: SegmentLabelMode = .symbol) {
        self.kind = kind
        self.enabled = enabled
        self.showText = showText
        self.labelMode = labelMode
    }

    enum CodingKeys: String, CodingKey {
        case kind, enabled, showText, labelMode
        /// 旧版本字段，仅用于迁移
        case showIcon
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(SegmentKind.self, forKey: .kind)
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        showText = (try? container.decodeIfPresent(Bool.self, forKey: .showText)) ?? true
        if let mode = try? container.decodeIfPresent(SegmentLabelMode.self, forKey: .labelMode) {
            labelMode = mode
        } else {
            let showIcon = (try? container.decodeIfPresent(Bool.self, forKey: .showIcon)) ?? true
            labelMode = showIcon ? .symbol : .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(showText, forKey: .showText)
        try container.encode(labelMode, forKey: .labelMode)
    }

    static var defaults: [SegmentConfig] {
        [
            SegmentConfig(kind: .cpu),
            SegmentConfig(kind: .thermal),
            SegmentConfig(kind: .memory),
            SegmentConfig(kind: .network),
            SegmentConfig(kind: .gpu, enabled: false),
            SegmentConfig(kind: .clipboard),
        ]
    }
}

enum TemperatureMode: String, Codable, CaseIterable, Identifiable {
    case average = "平均值"
    case maximum = "最高值"
    var id: String { rawValue }
}

// MARK: - 外观

enum InterfaceAppearance: String, Codable, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "夜览"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }
}

enum BarBackgroundStyle: String, Codable, CaseIterable, Identifiable {
    case none = "无"
    case solid = "纯色"
    // rawValue 参与持久化，保持旧值不变，界面文案通过 title 展示
    case glass = "毛玻璃"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "无"
        case .solid: return "纯色"
        case .glass: return "液态玻璃"
        }
    }
}

enum BarTextAlignment: String, Codable, CaseIterable, Identifiable {
    case leading = "靠左"
    case center = "居中"
    case trailing = "靠右"
    var id: String { rawValue }
}

struct BarAppearance: Codable {
    /// 模块之间的间距
    var segmentSpacing: Double = 6
    /// 状态栏左右内边距
    var horizontalPadding: Double = 6
    /// SF Symbol 图标字号
    var iconPointSize: Double = 11
    /// 旧版本的数值对齐选项。槽位排布后数值统一右对齐，这里只为兼容旧配置而保留。
    var textAlignment: BarTextAlignment = .leading

    var backgroundStyle: BarBackgroundStyle = .none
    var backgroundColor: String = "#1E1E1E"
    var backgroundOpacity: Double = 0.35
    var cornerRadius: Double = 6

    var useCustomTextColor: Bool = false
    var textColor: String = "#FFFFFF"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BarAppearance()
        segmentSpacing = (try? c.decodeIfPresent(Double.self, forKey: .segmentSpacing)) ?? d.segmentSpacing
        horizontalPadding = (try? c.decodeIfPresent(Double.self, forKey: .horizontalPadding)) ?? d.horizontalPadding
        iconPointSize = (try? c.decodeIfPresent(Double.self, forKey: .iconPointSize)) ?? d.iconPointSize
        textAlignment = (try? c.decodeIfPresent(BarTextAlignment.self, forKey: .textAlignment)) ?? d.textAlignment
        backgroundStyle = (try? c.decodeIfPresent(BarBackgroundStyle.self, forKey: .backgroundStyle)) ?? d.backgroundStyle
        backgroundColor = (try? c.decodeIfPresent(String.self, forKey: .backgroundColor)) ?? d.backgroundColor
        backgroundOpacity = (try? c.decodeIfPresent(Double.self, forKey: .backgroundOpacity)) ?? d.backgroundOpacity
        cornerRadius = (try? c.decodeIfPresent(Double.self, forKey: .cornerRadius)) ?? d.cornerRadius
        useCustomTextColor = (try? c.decodeIfPresent(Bool.self, forKey: .useCustomTextColor)) ?? d.useCustomTextColor
        textColor = (try? c.decodeIfPresent(String.self, forKey: .textColor)) ?? d.textColor
        normalize()
    }

    mutating func normalize() {
        // 模块之间至少留 5pt：再小相邻模块的文字（数值、徽章）就会粘在一起
        segmentSpacing = min(max(segmentSpacing, 5), 24)
        horizontalPadding = min(max(horizontalPadding, 0), 24)
        iconPointSize = min(max(iconPointSize, 8), 18)
        backgroundOpacity = min(max(backgroundOpacity, 0.05), 1)
        cornerRadius = min(max(cornerRadius, 0), 14)
    }
}

// MARK: - 全局快捷键

struct HotKeyConfig: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon: cmdKey / shiftKey / optionKey / controlKey
    var display: String

    static let optionCommandV = HotKeyConfig(
        keyCode: 9,
        modifiers: 2048 | 256,
        display: "⌥⌘V"
    )

    static let optionA = HotKeyConfig(
        keyCode: 0,
        modifiers: 2048,
        display: "⌥A"
    )

    static let optionCommandP = HotKeyConfig(
        keyCode: 35,
        modifiers: 2048 | 256,
        display: "⌥⌘P"
    )
}

// MARK: - 设置模型

struct AppSettings: Codable {
    var schemaVersion: Int = 1

    // 状态栏
    var segments: [SegmentConfig] = SegmentConfig.defaults
    var showCPUWithTemperature: Bool = false
    var barFontSize: Double = 12
    var temperatureMode: TemperatureMode = .average
    /// 数值变小时延迟收窄状态栏，避免数值来回跳时菜单栏跟着伸缩
    var stabilizeBarWidth: Bool = true

    /// 网速模块上下排列（下载在上、上传在下），用于节省横向空间
    var networkVertical: Bool = false

    // 外观
    var appearance: BarAppearance = BarAppearance()
    /// 面板与设置窗口的界面主题，不影响状态栏自定义颜色
    var interfaceAppearance: InterfaceAppearance = .system

    // 采样
    var metricsInterval: Double = 1.0
    var thermalInterval: Double = 3.0
    var clipboardPollInterval: Double = 0.3

    // 剪贴板
    var clipboardEnabled: Bool = true
    var clipboardPaused: Bool = false
    var clipboardMaxItems: Int = 500
    var skipSensitive: Bool = true
    var maxImageBytes: Int = 10 * 1024 * 1024
    /// 悬停预览时是否读取文本文件内容（会触发起系统文件访问授权）
    var previewFileContents: Bool = true
    var clipboardPanelHeight: Double = 460

    /// 启动后 / 每 24 小时自动向 GitHub 查询一次新版本（唯一的网络请求，可关闭）
    var autoCheckUpdates: Bool = true

    // 音乐
    /// 用户选择的音乐根目录（可多个），扫描结果缓存在 Application Support
    var musicFolders: [String] = []
    /// 播放器音量（0–1），独立于系统音量
    var musicVolume: Double = 0.7
    /// 菜单栏音乐模块只在正在播放时显示
    var musicSegmentOnlyWhilePlaying: Bool = false
    var musicPanelHeight: Double = 520

    // 图片查看器
    /// 是否启用单窗口复用模式（默认 false：每张图片独立开窗，方便多图对比）
    var imageViewerSingleWindow: Bool = false
    /// 是否开启纯鼠标滚轮直接缩放（默认 true：纯滚轮以光标为中心缩放，⌘+滚轮上下滚动，⇧+滚轮左右滚动；关闭时恢复滚轮滚动、⌘+滚轮缩放）
    var imageViewerScrollWheelZoom: Bool = true

    // 截图与贴图
    /// 区域截图全局快捷键（默认 ⌥A）
    var screenshotHotKey: HotKeyConfig? = .optionA
    /// 将剪贴板图片直接钉到屏幕的全局快捷键（默认 ⌥⌘P）
    var pinClipboardHotKey: HotKeyConfig? = .optionCommandP
    /// 截图静默保存目录（为空时使用 ~/Pictures/ClipStats）
    var screenshotSaveDirectory: String = ""
    /// 区域截图时是否自动识别并高亮鼠标下的窗口
    var screenshotDetectWindows: Bool = true
    /// 区域截图时是否显示像素放大镜与取色器
    var screenshotShowMagnifier: Bool = true
    /// 钉住的悬浮贴图是否跟随所有桌面空间（Spaces）
    var screenshotPinFollowSpaces: Bool = true

    /// 实际生效的截图保存目录 URL
    var resolvedScreenshotSaveDirectory: URL {
        let trimmed = screenshotSaveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Pictures", isDirectory: true)
        return pictures.appendingPathComponent("ClipStats", isDirectory: true)
    }

    // 系统
    var launchAtLogin: Bool = false
    var hotKey: HotKeyConfig? = .optionCommandV

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case segments, showCPUWithTemperature, barFontSize, temperatureMode, stabilizeBarWidth, networkVertical
        case appearance, interfaceAppearance
        case metricsInterval, thermalInterval, clipboardPollInterval
        case clipboardEnabled, clipboardPaused, clipboardMaxItems, skipSensitive, maxImageBytes, previewFileContents, clipboardPanelHeight
        case autoCheckUpdates
        case musicFolders, musicVolume, musicSegmentOnlyWhilePlaying, musicPanelHeight
        case imageViewerSingleWindow, imageViewerScrollWheelZoom
        case screenshotHotKey, pinClipboardHotKey, screenshotSaveDirectory, screenshotDetectWindows, screenshotShowMagnifier, screenshotPinFollowSpaces
        case launchAtLogin, hotKey
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? d.schemaVersion
        segments = (try? c.decodeIfPresent([SegmentConfig].self, forKey: .segments)) ?? d.segments
        showCPUWithTemperature = (try? c.decodeIfPresent(Bool.self, forKey: .showCPUWithTemperature)) ?? d.showCPUWithTemperature
        barFontSize = (try? c.decodeIfPresent(Double.self, forKey: .barFontSize)) ?? d.barFontSize
        temperatureMode = (try? c.decodeIfPresent(TemperatureMode.self, forKey: .temperatureMode)) ?? d.temperatureMode
        stabilizeBarWidth = (try? c.decodeIfPresent(Bool.self, forKey: .stabilizeBarWidth)) ?? d.stabilizeBarWidth
        networkVertical = (try? c.decodeIfPresent(Bool.self, forKey: .networkVertical)) ?? d.networkVertical
        appearance = (try? c.decodeIfPresent(BarAppearance.self, forKey: .appearance)) ?? d.appearance
        interfaceAppearance = (try? c.decodeIfPresent(InterfaceAppearance.self, forKey: .interfaceAppearance)) ?? d.interfaceAppearance
        metricsInterval = (try? c.decodeIfPresent(Double.self, forKey: .metricsInterval)) ?? d.metricsInterval
        thermalInterval = (try? c.decodeIfPresent(Double.self, forKey: .thermalInterval)) ?? d.thermalInterval
        clipboardPollInterval = (try? c.decodeIfPresent(Double.self, forKey: .clipboardPollInterval)) ?? d.clipboardPollInterval
        clipboardEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .clipboardEnabled)) ?? d.clipboardEnabled
        clipboardPaused = (try? c.decodeIfPresent(Bool.self, forKey: .clipboardPaused)) ?? d.clipboardPaused
        clipboardMaxItems = (try? c.decodeIfPresent(Int.self, forKey: .clipboardMaxItems)) ?? d.clipboardMaxItems
        skipSensitive = (try? c.decodeIfPresent(Bool.self, forKey: .skipSensitive)) ?? d.skipSensitive
        maxImageBytes = (try? c.decodeIfPresent(Int.self, forKey: .maxImageBytes)) ?? d.maxImageBytes
        previewFileContents = (try? c.decodeIfPresent(Bool.self, forKey: .previewFileContents)) ?? d.previewFileContents
        clipboardPanelHeight = (try? c.decodeIfPresent(Double.self, forKey: .clipboardPanelHeight)) ?? d.clipboardPanelHeight
        launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? d.launchAtLogin
        autoCheckUpdates = (try? c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates)) ?? d.autoCheckUpdates
        musicFolders = (try? c.decodeIfPresent([String].self, forKey: .musicFolders)) ?? d.musicFolders
        musicVolume = (try? c.decodeIfPresent(Double.self, forKey: .musicVolume)) ?? d.musicVolume
        musicSegmentOnlyWhilePlaying = (try? c.decodeIfPresent(Bool.self, forKey: .musicSegmentOnlyWhilePlaying)) ?? d.musicSegmentOnlyWhilePlaying
        musicPanelHeight = (try? c.decodeIfPresent(Double.self, forKey: .musicPanelHeight)) ?? d.musicPanelHeight
        imageViewerSingleWindow = (try? c.decodeIfPresent(Bool.self, forKey: .imageViewerSingleWindow)) ?? d.imageViewerSingleWindow
        imageViewerScrollWheelZoom = (try? c.decodeIfPresent(Bool.self, forKey: .imageViewerScrollWheelZoom)) ?? d.imageViewerScrollWheelZoom
        screenshotSaveDirectory = (try? c.decodeIfPresent(String.self, forKey: .screenshotSaveDirectory)) ?? d.screenshotSaveDirectory
        screenshotDetectWindows = (try? c.decodeIfPresent(Bool.self, forKey: .screenshotDetectWindows)) ?? d.screenshotDetectWindows
        screenshotShowMagnifier = (try? c.decodeIfPresent(Bool.self, forKey: .screenshotShowMagnifier)) ?? d.screenshotShowMagnifier
        screenshotPinFollowSpaces = (try? c.decodeIfPresent(Bool.self, forKey: .screenshotPinFollowSpaces)) ?? d.screenshotPinFollowSpaces
        if c.contains(.screenshotHotKey) {
            screenshotHotKey = try? c.decodeIfPresent(HotKeyConfig.self, forKey: .screenshotHotKey)
        } else {
            screenshotHotKey = d.screenshotHotKey
        }
        if c.contains(.pinClipboardHotKey) {
            pinClipboardHotKey = try? c.decodeIfPresent(HotKeyConfig.self, forKey: .pinClipboardHotKey)
        } else {
            pinClipboardHotKey = d.pinClipboardHotKey
        }
        if c.contains(.hotKey) {
            hotKey = try? c.decodeIfPresent(HotKeyConfig.self, forKey: .hotKey)
        } else {
            hotKey = d.hotKey
        }
        normalize()
    }

    /// 显式编码三个可选快捷键字段（nil 写入 JSON null），保证用户点击「清除」后重启不会回退成默认值；
    /// 同时兼容从旧版本（JSON 中完全缺少这些键）升级时自动填充默认快捷键。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(segments, forKey: .segments)
        try c.encode(showCPUWithTemperature, forKey: .showCPUWithTemperature)
        try c.encode(barFontSize, forKey: .barFontSize)
        try c.encode(temperatureMode, forKey: .temperatureMode)
        try c.encode(stabilizeBarWidth, forKey: .stabilizeBarWidth)
        try c.encode(networkVertical, forKey: .networkVertical)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(interfaceAppearance, forKey: .interfaceAppearance)
        try c.encode(metricsInterval, forKey: .metricsInterval)
        try c.encode(thermalInterval, forKey: .thermalInterval)
        try c.encode(clipboardPollInterval, forKey: .clipboardPollInterval)
        try c.encode(clipboardEnabled, forKey: .clipboardEnabled)
        try c.encode(clipboardPaused, forKey: .clipboardPaused)
        try c.encode(clipboardMaxItems, forKey: .clipboardMaxItems)
        try c.encode(skipSensitive, forKey: .skipSensitive)
        try c.encode(maxImageBytes, forKey: .maxImageBytes)
        try c.encode(previewFileContents, forKey: .previewFileContents)
        try c.encode(clipboardPanelHeight, forKey: .clipboardPanelHeight)
        try c.encode(autoCheckUpdates, forKey: .autoCheckUpdates)
        try c.encode(musicFolders, forKey: .musicFolders)
        try c.encode(musicVolume, forKey: .musicVolume)
        try c.encode(musicSegmentOnlyWhilePlaying, forKey: .musicSegmentOnlyWhilePlaying)
        try c.encode(musicPanelHeight, forKey: .musicPanelHeight)
        try c.encode(imageViewerSingleWindow, forKey: .imageViewerSingleWindow)
        try c.encode(imageViewerScrollWheelZoom, forKey: .imageViewerScrollWheelZoom)
        try c.encode(screenshotHotKey, forKey: .screenshotHotKey)
        try c.encode(pinClipboardHotKey, forKey: .pinClipboardHotKey)
        try c.encode(screenshotSaveDirectory, forKey: .screenshotSaveDirectory)
        try c.encode(screenshotDetectWindows, forKey: .screenshotDetectWindows)
        try c.encode(screenshotShowMagnifier, forKey: .screenshotShowMagnifier)
        try c.encode(screenshotPinFollowSpaces, forKey: .screenshotPinFollowSpaces)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(hotKey, forKey: .hotKey)
    }

    mutating func normalize() {
        // 保证所有模块都在列表里（新增模块自动追加），且顺序合法
        var seen = Set<SegmentKind>()
        var result: [SegmentConfig] = []
        for config in segments where !seen.contains(config.kind) {
            seen.insert(config.kind)
            result.append(config)
        }
        for kind in SegmentKind.allCases where !seen.contains(kind) {
            result.append(SegmentConfig(kind: kind, enabled: false))
        }
        segments = result
        // 音乐模块没有数值，也没有 0 宽的「无」标签模式，统一回落成图标
        for index in segments.indices where segments[index].kind == .music {
            if segments[index].labelMode == .none {
                segments[index].labelMode = .symbol
            }
        }
        metricsInterval = min(max(metricsInterval, 0.5), 10)
        thermalInterval = min(max(thermalInterval, 1), 30)
        clipboardPollInterval = min(max(clipboardPollInterval, 0.2), 5)
        clipboardMaxItems = min(max(clipboardMaxItems, 20), 5000)
        // 左右内边距不能为负：状态栏窗口宽度 = 内容 + 2 × 内边距，负值会把内容裁掉
        appearance.horizontalPadding = min(max(appearance.horizontalPadding, 0), 20)
        // 模块间距至少 5pt：再小相邻模块的文字/徽章就会粘在一起（「48°内存」）
        appearance.segmentSpacing = min(max(appearance.segmentSpacing, 5), 20)
        clipboardPanelHeight = min(max(clipboardPanelHeight, 300), 900)
        barFontSize = min(max(barFontSize, 10), 16)
        // 音乐库：去重并按标准路径保存；不存在/临时离线的目录也保留，等重新挂载后仍可扫描
        var seenFolders = Set<String>()
        musicFolders = musicFolders.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            // 统一成真实路径：/tmp、/var 等是符号链接，枚举结果与用户选择的写法可能不一致
            let path = PathCanonical.resolve(trimmed)
            guard !path.isEmpty, !seenFolders.contains(path) else { return nil }
            seenFolders.insert(path)
            return path
        }
        // 去掉被其它根目录包含的子目录：否则同一批曲目会被枚举两遍
        let orderedFolders = musicFolders
        musicFolders = orderedFolders.filter { path in
            !orderedFolders.contains { other in
                other != path && path.hasPrefix(other + "/")
            }
        }
        musicVolume = min(max(musicVolume, 0), 1)
        musicPanelHeight = min(max(musicPanelHeight, 320), 900)
    }
}

// MARK: - 设置存储

final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published var settings: AppSettings {
        didSet { persist() }
    }

    /// 任意设置变更后的回调（主线程）
    var onChange: ((AppSettings) -> Void)?

    private let defaultsKey = "clipstats.settings.v1"
    /// 允许通过环境变量指定独立的配置域（自检 / 便携运行）
    private let defaults: UserDefaults

    private init() {
        if let suite = ProcessInfo.processInfo.environment["CLIPSTATS_DEFAULTS_SUITE"],
           let scoped = UserDefaults(suiteName: suite) {
            defaults = scoped
        } else {
            defaults = .standard
        }
        if let data = defaults.data(forKey: defaultsKey),
           var decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            decoded.normalize()
            settings = decoded
        } else {
            settings = AppSettings()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: defaultsKey)
        onChange?(settings)
    }

    func set(_ transform: (inout AppSettings) -> Void) {
        var copy = settings
        transform(&copy)
        copy.normalize()
        settings = copy
    }

    func resetToDefaults() {
        settings = AppSettings()
    }

    func moveSegment(from source: IndexSet, to destination: Int) {
        set { $0.segments.move(fromOffsets: source, toOffset: destination) }
    }
}
