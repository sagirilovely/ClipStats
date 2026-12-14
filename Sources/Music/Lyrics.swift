import Foundation

// MARK: - 数据模型

/// 一行歌词。`time` 为 nil 表示这份 LRC 没有时间轴（纯文本歌词）。
struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double?
    let text: String
}

struct LyricsMetadata: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var by: String?
}

/// 一份解析后的 LRC。同步歌词按时间排序，纯文本歌词保留换行/空行。
struct MusicLyrics: Equatable {
    let lines: [LyricLine]
    let metadata: LyricsMetadata
    let isSynced: Bool

    /// 当前时间对应的歌词行：最后一条开始时间不晚于当前时间的行。
    /// 纯文本歌词没有时间轴，返回 nil。
    func activeIndex(at seconds: Double) -> Int? {
        guard isSynced else { return nil }
        var result: Int?
        for (index, line) in lines.enumerated() {
            guard let start = line.time else { continue }
            if start <= seconds + 0.05 {
                result = index
            } else {
                break
            }
        }
        return result
    }
}

// MARK: - 读取与缓存

/// 按曲目路径查找同名 `.lrc`，解析后缓存。
/// 文件读取放到后台队列，网络卷上的 LRC 也不会卡住面板。
final class LyricsLibrary: @unchecked Sendable {
    static let shared = LyricsLibrary()

    private let queue = DispatchQueue(label: "local.sagiri.clipstats.lyrics", qos: .userInitiated)
    /// path -> 解析结果；nil 表示「已经找过，但没有歌词」，避免反复扫目录
    private var cache: [String: MusicLyrics?] = [:]

    private init() {}

    func load(for track: MusicTrack, completion: @escaping (MusicLyrics?) -> Void) {
        if let cached = cache[track.path] {
            completion(cached)
            return
        }
        loadFresh(for: track, completion: completion)
    }

    func reload(for track: MusicTrack, completion: @escaping (MusicLyrics?) -> Void) {
        cache.removeValue(forKey: track.path)
        loadFresh(for: track, completion: completion)
    }

    private func loadFresh(for track: MusicTrack, completion: @escaping (MusicLyrics?) -> Void) {
        queue.async { [weak self] in
            let lyrics = LyricsParser.lyrics(for: track)
            DispatchQueue.main.async {
                self?.cache[track.path] = lyrics
                completion(lyrics)
            }
        }
    }
}

// MARK: - LRC 解析

enum LyricsParser {
    /// `[mm:ss]` / `[mm:ss.xx]` / `[mm:ss:xx]`，允许一行多个时间标签
    private static let timeRegex = try! NSRegularExpression(
        pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#
    )
    /// `[ti:...]`、`[ar:...]` 等元数据标签；未知标签直接忽略
    private static let metadataRegex = try! NSRegularExpression(
        pattern: #"^\[([A-Za-z]+):(.*)\]$"#
    )
    /// 增强 LRC 的逐字标签 `<mm:ss.xx>`；目前只取整行文本
    private static let wordTimeRegex = try! NSRegularExpression(
        pattern: #"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#
    )

    static func lyrics(for track: MusicTrack) -> MusicLyrics? {
        guard let url = lrcURL(for: track) else { return nil }
        guard let text = readText(at: url) else { return nil }
        return parse(text)
    }

    /// 常见 LRC 以 UTF-8 为主，老资源可能是 GBK/GB18030；按顺序尝试，避免整首歌直接没有歌词。
    private static func readText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }

        // UTF-16 必须先看 BOM：否则 GBK 字节也可能被当成合法 UTF-16，解出一堆乱码
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }

        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let gb = String(data: data, encoding: gb18030) { return gb }
        return String(data: data, encoding: .utf16)
    }

    /// 优先精确同名 `.lrc`，找不到再按大小写不敏感匹配 `.LRC` / `.Lrc`。
    static func lrcURL(for track: MusicTrack) -> URL? {
        let audioURL = URL(fileURLWithPath: track.path)
        let direct = audioURL.deletingPathExtension().appendingPathExtension("lrc")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }

        let directory = audioURL.deletingLastPathComponent()
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let stem = audioURL.deletingPathExtension().lastPathComponent
            .precomposedStringWithCanonicalMapping
            .lowercased()
        return items.first {
            $0.pathExtension.lowercased() == "lrc"
                && $0.deletingPathExtension().lastPathComponent
                    .precomposedStringWithCanonicalMapping
                    .lowercased() == stem
        }
    }

    static func parse(_ text: String) -> MusicLyrics? {
        var metadata = LyricsMetadata()
        var timed: [(time: Double, order: Int, text: String)] = []
        var plain: [String] = []
        var order = 0

        let normalized = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                // 时间轴里的空行只是间奏，跳过；纯文本歌词里的空行用来分隔段落
                if timed.isEmpty { plain.append("") }
                continue
            }

            let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)

            if let match = metadataRegex.firstMatch(in: line, range: fullRange) {
                let key = group(match, 1, in: line)?.lowercased() ?? ""
                let value = (group(match, 2, in: line) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                switch key {
                case "ti": metadata.title = value
                case "ar": metadata.artist = value
                case "al": metadata.album = value
                case "by": metadata.by = value
                default: break
                }
                continue
            }

            let matches = timeRegex.matches(in: line, range: fullRange)
            guard !matches.isEmpty else {
                // 有时间轴的歌词里，偶尔夹着「该歌词不支持自动滚动」这类提示；忽略它
                if timed.isEmpty { plain.append(line) }
                continue
            }

            var content = timeRegex.stringByReplacingMatches(
                in: line,
                range: fullRange,
                withTemplate: ""
            )
            content = wordTimeRegex.stringByReplacingMatches(
                in: content,
                range: NSRange(content.startIndex..<content.endIndex, in: content),
                withTemplate: ""
            )
            content = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }

            for match in matches {
                guard let minute = number(match, 1, in: line),
                      let second = number(match, 2, in: line) else { continue }
                let fraction = group(match, 3, in: line) ?? ""
                let milliseconds = fractionMilliseconds(fraction)
                let timestamp = Double(minute) * 60 + Double(second) + milliseconds / 1000
                timed.append((timestamp, order, content))
                order += 1
            }
        }

        if !timed.isEmpty {
            timed.sort { lhs, rhs in
                lhs.time == rhs.time ? lhs.order < rhs.order : lhs.time < rhs.time
            }
            let lines = timed.enumerated().map { index, item in
                LyricLine(id: index, time: item.time, text: item.text)
            }
            return MusicLyrics(lines: lines, metadata: metadata, isSynced: true)
        }

        // 纯文本歌词：保留段落空行，但去掉首尾空白
        while plain.first?.isEmpty == true { plain.removeFirst() }
        while plain.last?.isEmpty == true { plain.removeLast() }
        guard plain.contains(where: { !$0.isEmpty }) else { return nil }

        let lines = plain.enumerated().map { index, text in
            LyricLine(id: index, time: nil, text: text)
        }
        return MusicLyrics(lines: lines, metadata: metadata, isSynced: false)
    }

    // MARK: - 正则辅助

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> String? {
        guard index < match.numberOfRanges,
              let range = Range(match.range(at: index), in: string) else { return nil }
        return String(string[range])
    }

    private static func number(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> Int? {
        group(match, index, in: string).flatMap(Int.init)
    }

    /// `.5` = 500ms，`.50` = 500ms，`.500` = 500ms；兼容两位的百分秒写法
    private static func fractionMilliseconds(_ fraction: String) -> Double {
        guard !fraction.isEmpty else { return 0 }
        let padded: String
        if fraction.count >= 3 {
            padded = String(fraction.prefix(3))
        } else {
            padded = fraction + String(repeating: "0", count: 3 - fraction.count)
        }
        return Double(padded) ?? 0
    }
}
