import Foundation

/// 压缩包格式识别、分卷识别与首卷归一化。
///
/// 这个文件同时会被主 App 和访达扩展编译，必须只依赖 Foundation。
enum ArchiveFormats {

    /// 7-Zip 能读取的常见扩展名（详见 `7zz i`）。
    static let extractableExtensions: Set<String> = [
        "zip", "zipx", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2",
        "xz", "txz", "zst", "tzst", "lz4", "lzma", "tlz", "z", "cab", "arj",
        "lzh", "lha", "cpio", "iso", "wim", "swm", "esd", "deb", "rpm", "jar",
        "war", "ear", "apk", "ipa", "xpi", "crx", "nupkg", "msi", "chm", "udf",
        "vhd", "vhdx", "vmdk", "qcow2", "squashfs", "cramfs", "ext", "ext2",
        "ext3", "ext4", "hfs", "hfsx", "dmg", "xar", "pkg", "ar", "a", "lib",
        "001", "lz", "uue", "bzip2", "gzip", "sfx",
    ]

    static func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extractableExtensions.contains(ext) { return true }
        if ext.range(of: #"^r\d{2,}$"#, options: .regularExpression) != nil { return true }
        if ext.range(of: #"^\d{3,}$"#, options: .regularExpression) != nil { return true }
        if ext.range(of: #"^z\d{2,}$"#, options: .regularExpression) != nil { return true }
        return false
    }

    static func isArchive(path: String) -> Bool {
        isArchive(URL(fileURLWithPath: path))
    }

    /// 是否像分卷的一部分（part01 / r00 / z01 / .001）。
    static func isVolumePart(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.range(of: #"\.part\d+\.rar$"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.r\d{2,}$"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.z\d{2,}$"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.\d{3,}$"#, options: .regularExpression) != nil { return true }
        return false
    }

    static func isZIP(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "zip" || ext == "zipx" { return true }
        if ext.range(of: #"^z\d{2,}$"#, options: .regularExpression) != nil { return true }
        return false
    }

    static func isRAR(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "rar" { return true }
        return ext.range(of: #"^r\d{2,}$"#, options: .regularExpression) != nil
    }

    static func isTarCompressed(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if ["tgz", "tbz", "tbz2", "txz", "tzst", "tlz"].contains(ext) { return true }
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz4",
                       ".tar.z", ".tar.lzma", ".tar.lz", ".tar.br"] where lower.hasSuffix(suffix) {
            return true
        }
        return false
    }

    // MARK: - 分卷

    struct VolumeInfo {
        /// 第一卷（应当交给 7zz 的路径）
        let first: URL
        /// 当前路径在分卷中的序号（第一卷为 1）
        let index: Int
        /// 同目录下能扫描到的分卷总数
        let count: Int
    }

    /// 识别分卷；不是分卷时返回 nil。只做同目录文件名扫描，不读文件内容。
    static func volumeInfo(_ url: URL) -> VolumeInfo? {
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []

        // name.part01.rar / name.part1.rar
        if let m = captures(#"^(.*)\.part(\d+)\.rar$"#, name), let base = m.first,
           let digits = m.last, let index = Int(digits), (0...999_999).contains(index) {
            let pattern = #"^\#(NSRegularExpression.escapedPattern(for: base))\.part(\d+)\.rar$"#
            let matches = numberedFiles(siblings, pattern: pattern)
            guard let minMatch = matches.min(by: { $0.index < $1.index }) else { return nil }
            let firstURL: URL
            if minMatch.index > 1 {
                let padded = String(format: "%0\(digits.count)d", 1)
                firstURL = dir.appendingPathComponent("\(base).part\(padded).rar")
            } else {
                firstURL = dir.appendingPathComponent(minMatch.name)
            }
            return VolumeInfo(first: firstURL, index: index, count: matches.count)
        }

        // name.r00 / name.r01：第一卷是 name.rar
        if let m = captures(#"^(.*)\.r(\d{2,})$"#, name), let base = m.first,
           let index = Int(m.last ?? ""), (0...999_999).contains(index) {
            let first = dir.appendingPathComponent(base + ".rar")
            let pattern = #"^\#(NSRegularExpression.escapedPattern(for: base))\.r\d{2,}$"#
            let count = numberedFiles(siblings, pattern: pattern).count + 1
            guard FileManager.default.fileExists(atPath: first.path) else { return nil }
            return VolumeInfo(first: first, index: index + 2, count: count)
        }

        // name.7z.001 / name.zip.001 / name.001
        if let m = captures(#"^(.*)\.(\d{3,})$"#, name), let base = m.first,
           let digits = m.last, let index = Int(digits), (0...999_999).contains(index) {
            let pattern = #"^\#(NSRegularExpression.escapedPattern(for: base))\.\d{3,}$"#
            let matches = numberedFiles(siblings, pattern: pattern)
            guard let minMatch = matches.min(by: { $0.index < $1.index }) else { return nil }
            let firstURL: URL
            if minMatch.index > 1 {
                let padded = String(format: "%0\(digits.count)d", 1)
                firstURL = dir.appendingPathComponent("\(base).\(padded)")
            } else {
                firstURL = dir.appendingPathComponent(minMatch.name)
            }
            return VolumeInfo(first: firstURL, index: index, count: matches.count)
        }

        // name.z01 ... name.zip（WinZip 分卷：第一卷是 .z01）
        if let m = captures(#"^(.*)\.z(\d{2,})$"#, name), let base = m.first,
           let index = Int(m.last ?? ""), (0...999_999).contains(index) {
            let first = dir.appendingPathComponent("\(base).z01")
            let pattern = #"^\#(NSRegularExpression.escapedPattern(for: base))\.z\d{2,}$"#
            let count = numberedFiles(siblings, pattern: pattern).count + 1
            guard FileManager.default.fileExists(atPath: first.path) else { return nil }
            return VolumeInfo(first: first, index: index, count: count)
        }

        // 选中了 WinZip 分卷的最后一个 .zip：如果同目录有 .z01，第一卷是 .z01
        if url.pathExtension.lowercased() == "zip" {
            let base = url.deletingPathExtension().lastPathComponent
            let first = dir.appendingPathComponent("\(base).z01")
            if FileManager.default.fileExists(atPath: first.path) {
                let pattern = #"^\#(NSRegularExpression.escapedPattern(for: base))\.z\d{2,}$"#
                let count = numberedFiles(siblings, pattern: pattern).count + 1
                return VolumeInfo(first: first, index: count, count: count)
            }
        }

        return nil
    }

    /// 用户可能选中任意一卷；统一解析成第一卷。无法定位第一卷时返回 nil。
    static func firstVolume(for url: URL) -> URL? {
        if let info = volumeInfo(url) {
            return info.first
        }
        return url
    }

    // MARK: - 名称

    /// `foo.tar.gz` / `foo.7z.001` / `foo.part01.rar` → `foo`
    static func archiveBaseName(_ url: URL) -> String {
        var base = url.lastPathComponent
        let patterns = [
            #"\.part\d+\.rar$"#,
            #"\.r\d{2,}$"#,
            #"\.z\d{2,}$"#,
            #"\.\d{3,}$"#,
        ]
        for pattern in patterns {
            if let range = base.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                base.removeSubrange(range)
                break
            }
        }
        let lower = base.lowercased()
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz4",
                       ".tar.z", ".tar.lzma", ".tar.lz", ".tar.br"] where lower.hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        if let dot = base.lastIndex(of: "."), dot != base.startIndex {
            base = String(base[..<dot])
        }
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "解压结果" : trimmed
    }

    // MARK: - 私有

    private static func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var output: [String] = []
        for index in 1..<match.numberOfRanges {
            let range = match.range(at: index)
            output.append(range.location == NSNotFound ? "" : (text as NSString).substring(with: range))
        }
        return output
    }

    private struct NumberedFile {
        let name: String
        let index: Int
    }

    private static func numberedFiles(_ names: [String], pattern: String) -> [NumberedFile] {
        guard let filter = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let numberRegex = try? NSRegularExpression(pattern: #"(\d+)(?!.*\d)"#) else { return [] }
        var result: [NumberedFile] = []
        for name in names {
            let range = NSRange(location: 0, length: (name as NSString).length)
            guard filter.firstMatch(in: name, range: range) != nil,
                  let numberMatch = numberRegex.firstMatch(in: name, range: range) else { continue }
            let numberRange = numberMatch.range(at: 1)
            guard numberRange.location != NSNotFound,
                  let index = Int((name as NSString).substring(with: numberRange)),
                  (0...999_999).contains(index) else { continue }
            result.append(NumberedFile(name: name, index: index))
        }
        return result
    }
}
