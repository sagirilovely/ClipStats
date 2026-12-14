import Foundation

/// 压缩包内的一个条目。
struct ArchiveEntry: Identifiable, Hashable {
    /// 传给 7zz / bsdtar 的原始路径（保留 `./`、`../`、结尾 `/` 等）
    let path: String
    /// 展示与落位使用的规范化路径（去掉 `./` 前缀与结尾 `/`）
    let displayPath: String
    let isDirectory: Bool
    let size: Int64
    let packedSize: Int64
    let modifiedText: String
    let encrypted: Bool
    let crc: String
    let method: String

    var id: String { path }
    var name: String { (displayPath as NSString).lastPathComponent }
    var parentPath: String { (displayPath as NSString).deletingLastPathComponent }

    init(path: String, displayPath: String? = nil, isDirectory: Bool,
         size: Int64 = 0, packedSize: Int64 = 0, modifiedText: String = "",
         encrypted: Bool = false, crc: String = "", method: String = "") {
        self.path = path
        self.displayPath = displayPath ?? ArchivePath.normalized(path)
        self.isDirectory = isDirectory
        self.size = size
        self.packedSize = packedSize
        self.modifiedText = modifiedText
        self.encrypted = encrypted
        self.crc = crc
        self.method = method
    }
}

extension Int64 {
    /// 归档条目的大小来自不可信文件；用饱和加法避免溢出 trap。
    func saturatingAdd(_ other: Int64) -> Int64 {
        let (result, overflow) = addingReportingOverflow(other)
        if overflow { return other >= 0 ? .max : .min }
        return result
    }
}

enum ArchiveEngine {
    /// 7-Zip（主引擎）
    case sevenZip
    /// 老编码文件名兜底：系统 bsdtar + hdrcharset=GB18030
    case bsdtarLegacy
}

struct ArchiveInfo {
    let url: URL
    let engine: ArchiveEngine
    let type: String
    let solid: Bool
    let volumes: Int
    let entries: [ArchiveEntry]
    let headersEncrypted: Bool
    let hasEncryptedEntries: Bool
    let hasUnsafePaths: Bool
    /// 7zz 解出的文件名疑似乱码，已切换/需要切换编码兜底
    let legacyEncoding: Bool

    var displayName: String { url.lastPathComponent }
    var fileCount: Int { entries.filter { !$0.isDirectory }.count }
    var totalSize: Int64 { entries.reduce(0) { $0.saturatingAdd(max(0, $1.size)) } }

    /// 解压后可能落在目标目录顶层的第一级名称（去重、保序，忽略 macOS 元数据）
    var topLevelNames: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries {
            guard !ArchivePath.isAppleMetadata(entry.displayPath) else { continue }
            let components = entry.displayPath.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = components.first else { continue }
            let name = String(first)
            if seen.insert(name).inserted { result.append(name) }
        }
        return result
    }

    var hasAnyEncryption: Bool { headersEncrypted || hasEncryptedEntries }

    var volumeText: String? {
        volumes > 1 ? "\(volumes) 卷" : nil
    }
}

/// 归档内的路径工具。
enum ArchivePath {
    /// `./dir//a.txt/` → `dir/a.txt`
    static func normalized(_ raw: String) -> String {
        var path = raw
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// 解析为安全的相对路径；包含 `..` 或绝对路径时返回 nil。
    static func safeComponents(_ raw: String) -> [String]? {
        if raw.hasPrefix("/") { return nil }
        var result: [String] = []
        for component in raw.split(separator: "/", omittingEmptySubsequences: false) {
            if component == ".." { return nil }
            if component.isEmpty || component == "." { continue }
            result.append(String(component))
        }
        return result
    }

    /// macOS 归档元数据：`__MACOSX/` 与 `._foo`。默认不展示、不解压。
    static func isAppleMetadata(_ raw: String) -> Bool {
        for component in raw.split(separator: "/") where component != "." {
            if component == "__MACOSX" || component.hasPrefix("._") { return true }
        }
        return false
    }

    /// 7zz 在 macOS 上遇到非 UTF-8 文件名时会产生 U+FFFE/U+FFF0 一类的替换字符。
    static func looksMojibake(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xE000...0xF8FF, 0xFFF0...0xFFFF, 0xFFFD:
                return true
            default:
                break
            }
        }
        return false
    }
}
