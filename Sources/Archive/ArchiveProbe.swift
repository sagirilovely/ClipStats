import Foundation

enum ArchiveProbeOutcome {
    case ok(ArchiveInfo)
    case needsPassword
    case wrongPassword
    case failure(String)
}

enum ArchiveProbe {

    /// 列表 + 加密探测。`password == nil` 时使用空密码（`-p`），不会弹交互式提示。
    static func probe(url: URL, password: String?, assumeHeadersEncrypted: Bool = false) -> ArchiveProbeOutcome {
        let archive = ArchiveFormats.firstVolume(for: url) ?? url
        guard FileManager.default.fileExists(atPath: archive.path) else {
            if let info = ArchiveFormats.volumeInfo(url), info.index > 1 {
                return .failure("缺少第 1 卷：\(info.first.lastPathComponent)")
            }
            return .failure("找不到压缩包：\(url.lastPathComponent)")
        }
        guard let sevenZip = ArchiveRunner.sevenZipURL() else {
            return .failure("未找到解压引擎 7zz，请重新安装 ClipStats。")
        }

        let result: ArchiveCommandResult
        if ArchiveFormats.isTarCompressed(archive) {
            result = ArchiveRunner.run([
                ArchiveStage(executable: sevenZip,
                             args: ["x", "-so", "-p", "--", archive.path],
                             stdinText: nil),
                ArchiveStage(executable: sevenZip,
                             args: ["l", "-si", "-ttar", "-slt"],
                             stdinText: nil),
            ])
        } else {
            var args = ["l", "-slt"]
            var stdinText: String?
            if let password, !password.isEmpty {
                // 不传 -p：7zz 会从 stdin 读取密码，避免密码出现在进程参数里。
                stdinText = password + "\n"
            } else {
                // 单独一个 -p = 空密码，明确告诉 7zz 不要交互式提问。
                args.append("-p")
            }
            args.append("--")
            args.append(archive.path)
            result = ArchiveRunner.run([
                ArchiveStage(executable: sevenZip, args: args, stdinText: stdinText)
            ])
        }

        if result.status != 0, isPasswordFailure(result) {
            return (password?.isEmpty ?? true) ? .needsPassword : .wrongPassword
        }
        if result.stageStatuses.count > 1, result.pipelineFailed {
            return .failure("压缩包不完整或解压流中断，可能缺少分卷或文件已损坏。")
        }
        if result.status != 0 {
            return .failure(ArchiveRunner.friendlyError(from: result))
        }

        let parsed = parseListing(result.output)
        guard let parsed else {
            if result.status != 0 {
                return .failure(ArchiveRunner.friendlyError(from: result))
            }
            return .failure("无法读取压缩包内容，文件可能已损坏。")
        }

        var info = ArchiveInfo(
            url: archive,
            engine: .sevenZip,
            type: parsed.type,
            solid: parsed.solid,
            volumes: max(parsed.volumes, 1),
            entries: parsed.entries,
            headersEncrypted: assumeHeadersEncrypted,
            hasEncryptedEntries: parsed.entries.contains { $0.encrypted },
            hasUnsafePaths: parsed.hasUnsafePaths,
            legacyEncoding: false
        )

        // 老编码文件名：ZIP 直接读中央目录判断；RAR 用 7zz 输出的乱码特征判断。
        let legacy: Bool
        if ArchiveFormats.isZIP(archive) {
            legacy = ZipInspector.hasLegacyNames(archive)
                || info.entries.contains { ArchivePath.looksMojibake($0.displayPath) }
        } else if ArchiveFormats.isRAR(archive) {
            legacy = info.entries.contains { ArchivePath.looksMojibake($0.displayPath) }
        } else {
            legacy = false
        }

        if legacy {
            if info.hasEncryptedEntries || info.volumes > 1 {
                // 加密/分卷无法交给 bsdtar 兜底，保留 7zz 结果，由 UI 明确提示。
                info = replacing(info, legacyEncoding: true)
                return .ok(info)
            }
            if let entries = legacyEntries(for: archive), !entries.isEmpty {
                info = ArchiveInfo(
                    url: archive,
                    engine: .bsdtarLegacy,
                    type: parsed.type.isEmpty ? "压缩包" : parsed.type,
                    solid: parsed.solid,
                    volumes: max(parsed.volumes, 1),
                    entries: entries,
                    headersEncrypted: false,
                    hasEncryptedEntries: false,
                    hasUnsafePaths: entries.contains { ArchivePath.safeComponents($0.path) == nil },
                    legacyEncoding: true
                )
                return .ok(info)
            }
            info = replacing(info, legacyEncoding: true)
        }
        return .ok(info)
    }

    // MARK: - 7zz 列表解析

    struct ParsedListing {
        var type = ""
        var solid = false
        var volumes = 1
        var entries: [ArchiveEntry] = []
        var hasUnsafePaths = false
    }

    static func parseListing(_ output: String) -> ParsedListing? {
        let lines = output.components(separatedBy: "\n")
        let separator = lines.lastIndex { $0.trimmingCharacters(in: .whitespaces) == "----------" }
        let headerLines = separator.map { Array(lines[..<$0]) } ?? lines
        let entryLines = separator.map { Array(lines[($0 + 1)...]) } ?? []

        var parsed = ParsedListing()
        var sawType = false

        for raw in headerLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: " = ") else { continue }
            let key = String(line[..<range.lowerBound])
            let value = String(line[range.upperBound...])
            switch key {
            case "Type":
                parsed.type = value
                sawType = true
            case "Solid":
                parsed.solid = value == "+"
            case "Volumes":
                parsed.volumes = Int(value) ?? parsed.volumes
            default:
                break
            }
        }

        guard sawType || separator != nil else { return nil }

        func flush(_ block: [String: String]) {
            guard let rawPath = block["Path"], !rawPath.isEmpty else { return }
            guard !ArchivePath.isAppleMetadata(rawPath) else { return }
            let attributes = block["Attributes"] ?? ""
            let isDirectory = block["Folder"] == "+"
                || attributes.hasPrefix("D")
                || rawPath.hasSuffix("/")
            let size = Int64(block["Size"] ?? "") ?? 0
            let packed = Int64(block["Packed Size"] ?? "") ?? 0
            let entry = ArchiveEntry(
                path: rawPath,
                isDirectory: isDirectory,
                size: size,
                packedSize: packed,
                modifiedText: block["Modified"] ?? "",
                encrypted: block["Encrypted"] == "+",
                crc: block["CRC"] ?? "",
                method: block["Method"] ?? ""
            )
            if ArchivePath.safeComponents(rawPath) == nil {
                parsed.hasUnsafePaths = true
            }
            parsed.entries.append(entry)
        }

        var block: [String: String] = [:]
        for raw in entryLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush(block)
                block = [:]
                continue
            }
            guard let range = line.range(of: " = ") else {
                if line.hasSuffix(" =") {
                    block[String(line.dropLast(2))] = ""
                }
                continue
            }
            let key = String(line[..<range.lowerBound])
            let value = String(line[range.upperBound...])
            if key == "Path", block["Path"] != nil {
                flush(block)
                block = [:]
            }
            block[key] = value
        }
        flush(block)

        return parsed
    }

    // MARK: - bsdtar 老编码兜底

    private static func legacyEntries(for archive: URL) -> [ArchiveEntry]? {
        guard let bsdtar = ArchiveRunner.bsdtarURL() else { return nil }
        let result = ArchiveRunner.run([
            ArchiveStage(executable: bsdtar,
                         args: ["--options", "hdrcharset=GB18030", "-tvf", archive.path],
                         stdinText: nil)
        ])
        guard result.status == 0, !result.output.isEmpty else { return nil }

        var entries: [ArchiveEntry] = []
        for line in result.output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("bsdtar:") else { continue }
            guard let entry = parseBsdtarLine(trimmed) else { continue }
            if ArchivePath.isAppleMetadata(entry.displayPath) { continue }
            entries.append(entry)
        }
        return entries.isEmpty ? nil : entries
    }

    private static func parseBsdtarLine(_ line: String) -> ArchiveEntry? {
        // -rw-rw-r--  0 0      0           2 Nov 30  1979 目录/中文资料.txt
        let pattern = #"^(\S+)\s+\S+\s+\S+\s+\S+\s+(\d+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line,
                                           range: NSRange(location: 0, length: (line as NSString).length)),
              match.numberOfRanges >= 7 else { return nil }
        let ns = line as NSString
        func group(_ index: Int) -> String { ns.substring(with: match.range(at: index)) }
        let permissions = group(1)
        let size = Int64(group(2)) ?? 0
        var name = group(6).trimmingCharacters(in: .whitespaces)
        if let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty else { return nil }
        return ArchiveEntry(
            path: name,
            isDirectory: permissions.hasPrefix("d") || name.hasSuffix("/"),
            size: size,
            modifiedText: "\(group(3)) \(group(4)) \(group(5))"
        )
    }

    // MARK: - 私有

    private static func isPasswordFailure(_ result: ArchiveCommandResult) -> Bool {
        let output = result.output
        return output.contains("Cannot open encrypted archive")
            || output.contains("Wrong password")
            || output.contains("Data Error in encrypted file")
            || (result.status == 255 && output.contains("password"))
    }

    private static func replacing(_ info: ArchiveInfo, legacyEncoding: Bool) -> ArchiveInfo {
        ArchiveInfo(
            url: info.url,
            engine: info.engine,
            type: info.type,
            solid: info.solid,
            volumes: info.volumes,
            entries: info.entries,
            headersEncrypted: info.headersEncrypted,
            hasEncryptedEntries: info.hasEncryptedEntries,
            hasUnsafePaths: info.hasUnsafePaths,
            legacyEncoding: legacyEncoding
        )
    }
}
