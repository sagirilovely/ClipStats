import Foundation

enum ArchiveCompressionFormat: String, CaseIterable, Identifiable {
    case zip
    case sevenZip
    case tarGz

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7z"
        case .tarGz: return "tar.gz"
        }
    }

    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .tarGz: return "tar.gz"
        }
    }

    var supportsEncryption: Bool {
        self != .tarGz
    }

    var supportsHeaderEncryption: Bool {
        self == .sevenZip
    }

    var supportsSplitVolume: Bool {
        self != .tarGz
    }
}

enum ArchiveCompressionLevel: Int, CaseIterable, Identifiable {
    case store = 0
    case fast = 1
    case normal = 5
    case maximum = 9

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .store: return "仅存储"
        case .fast: return "快速"
        case .normal: return "标准"
        case .maximum: return "极限"
        }
    }
}

struct ArchiveCompressionRequest {
    let sources: [URL]
    let destinationDirectory: URL
    let archiveName: String
    let format: ArchiveCompressionFormat
    let level: ArchiveCompressionLevel
    let password: String?
    let encryptHeaders: Bool
    /// 传给 7zz 的分卷参数（例如 "100m" / "1g"），nil 表示不分卷。
    let splitVolumeSpec: String?
    let excludeAppleMetadata: Bool

    var fileName: String {
        let base = Self.sanitizedArchiveName(archiveName)
        let ext = format.fileExtension
        if base.lowercased().hasSuffix("." + ext) {
            return base
        }
        return "\(base).\(ext)"
    }

    var previewFileName: String {
        if format.supportsSplitVolume, splitVolumeSpec != nil {
            return fileName + ".001"
        }
        return fileName
    }

    static func sanitizedArchiveName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "归档" : trimmed
    }

    static func defaultArchiveName(for sources: [URL]) -> String {
        guard let first = sources.first else { return "归档" }
        if sources.count == 1 {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
                return sanitizedArchiveName(first.lastPathComponent)
            }
            let stem = first.deletingPathExtension().lastPathComponent
            return sanitizedArchiveName(stem.isEmpty ? first.lastPathComponent : stem)
        }
        let parent = first.deletingLastPathComponent().lastPathComponent
        return sanitizedArchiveName(parent.isEmpty || parent == "/" ? "归档" : parent)
    }
}

struct ArchiveCompressionOutcome {
    let success: Bool
    let cancelled: Bool
    let message: String
    let destination: URL
    let createdItems: [URL]
}

/// 一次压缩任务。写入同卷隐藏临时目录，完成后原子移入目标目录；取消或失败自动清理临时文件。
final class ArchiveCompressionTask {

    let id: UUID
    private let request: ArchiveCompressionRequest
    private let onEvent: (ArchiveJobEvent) -> Void
    private let completion: (ArchiveCompressionOutcome) -> Void

    private var job: ArchiveJob?
    private var tempURL: URL?
    private var cancelled = false
    private var completed = false

    init(id: UUID = UUID(),
         request: ArchiveCompressionRequest,
         onEvent: @escaping (ArchiveJobEvent) -> Void,
         completion: @escaping (ArchiveCompressionOutcome) -> Void) {
        self.id = id
        self.request = request
        self.onEvent = onEvent
        self.completion = completion
    }

    func start() {
        cleanupStaleTempDirs(in: request.destinationDirectory)
        guard !request.sources.isEmpty else {
            finishFailure("没有可压缩的文件或文件夹。")
            return
        }
        guard let sevenZip = ArchiveRunner.sevenZipURL() else {
            finishFailure("未找到压缩引擎 7zz，请重新安装 ClipStats。")
            return
        }

        let temp = request.destinationDirectory
            .appendingPathComponent(".clipstats-compress-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temp.path)
        } catch {
            finishFailure("无法创建临时目录：\(error.localizedDescription)")
            return
        }
        tempURL = temp

        let outputArchive = temp.appendingPathComponent(request.fileName)
        let (workingDir, sourceArgs) = resolvedSources(request.sources)
        let stages = buildStages(sevenZip: sevenZip, outputArchive: outputArchive, sourceArgs: sourceArgs)

        let job = ArchiveJob(stages: stages, currentDirectory: workingDir)
        job.onEvent = onEvent
        self.job = job
        job.start { [weak self] result in
            self?.handle(result)
        }
    }

    func cancel() {
        cancelled = true
        job?.cancel()
    }

    deinit {
        if !completed {
            job?.cancel()
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    // MARK: - 命令构建

    private func buildStages(sevenZip: URL, outputArchive: URL, sourceArgs: [String]) -> [ArchiveStage] {
        // 始终排除本工具自身的临时目录，防止用户将保存位置选在源文件夹内部时发生递归自打包。
        var exclusions = ["-xr!.clipstats-compress-*", "-xr!.clipstats-extract-*"]
        if request.excludeAppleMetadata {
            exclusions.append(contentsOf: ["-xr!.DS_Store", "-xr!__MACOSX", "-xr!._*"])
        }

        if request.format == .tarGz {
            var tarArgs = ["a", "-ttar", "-so", "-y"]
            tarArgs.append(contentsOf: exclusions)
            tarArgs.append("--")
            tarArgs.append("archive.tar")
            tarArgs.append(contentsOf: sourceArgs)

            let gzArgs = ["a", "-si", "-tgzip", "-mx=\(request.level.rawValue)",
                          "-bsp1", "-bb1", "-y", "--", outputArchive.path]
            return [
                ArchiveStage(executable: sevenZip, args: tarArgs, stdinText: nil),
                ArchiveStage(executable: sevenZip, args: gzArgs, stdinText: nil),
            ]
        }

        var args = ["a",
                    request.format == .zip ? "-tzip" : "-t7z",
                    "-mx=\(request.level.rawValue)",
                    "-bsp1", "-bb1", "-y"]
        args.append(contentsOf: exclusions)

        var stdinText: String?
        if request.format.supportsEncryption, let password = request.password, !password.isEmpty {
            // 通过 stdin 传入密码，避免密码出现在进程命令行参数中。
            args.append("-p")
            if request.format == .zip {
                args.append("-mem=AES256")
            } else if request.format == .sevenZip && request.encryptHeaders {
                args.append("-mhe=on")
            }
            stdinText = "\(password)\n\(password)\n"
        }

        if request.format.supportsSplitVolume, let spec = request.splitVolumeSpec, !spec.isEmpty {
            args.append("-v\(spec)")
        }

        args.append("--")
        args.append(outputArchive.path)
        args.append(contentsOf: sourceArgs)
        return [ArchiveStage(executable: sevenZip, args: args, stdinText: stdinText)]
    }

    private func resolvedSources(_ sources: [URL]) -> (URL?, [String]) {
        let parents = Set(sources.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        if parents.count == 1, let parentPath = parents.first {
            return (URL(fileURLWithPath: parentPath, isDirectory: true), sources.map(\.lastPathComponent))
        }
        return (nil, sources.map(\.path))
    }

    // MARK: - 结果处理

    private func handle(_ result: ArchiveCommandResult) {
        guard let temp = tempURL else { return }

        if cancelled || result.cancelled {
            cleanup(temp)
            finish(ArchiveCompressionOutcome(
                success: false, cancelled: true,
                message: "已取消。", destination: request.destinationDirectory, createdItems: []
            ))
            return
        }

        if result.stageStatuses.count > 1, result.pipelineFailed {
            cleanup(temp)
            finish(ArchiveCompressionOutcome(
                success: false, cancelled: false,
                message: "压缩流中断，未能完成打包。",
                destination: request.destinationDirectory, createdItems: []
            ))
            return
        }

        if result.status > 1 {
            cleanup(temp)
            finish(ArchiveCompressionOutcome(
                success: false, cancelled: false,
                message: ArchiveRunner.friendlyError(from: result, operation: "压缩"),
                destination: request.destinationDirectory, createdItems: []
            ))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                try? FileManager.default.removeItem(at: temp)
                return
            }
            do {
                let moved = try self.moveOutputsIntoPlace(from: temp)
                self.cleanup(temp)
                DispatchQueue.main.async {
                    let countText = moved.count > 1 ? "（共 \(moved.count) 卷）" : ""
                    let msg = result.status == 1
                        ? "部分文件有警告，已完成压缩\(countText)。"
                        : "压缩完成\(countText)。"
                    self.finish(ArchiveCompressionOutcome(
                        success: true, cancelled: false,
                        message: msg,
                        destination: self.request.destinationDirectory,
                        createdItems: moved
                    ))
                }
            } catch {
                self.cleanup(temp)
                DispatchQueue.main.async {
                    self.finish(ArchiveCompressionOutcome(
                        success: false, cancelled: false,
                        message: "压缩完成但写入目标失败：\(error.localizedDescription)",
                        destination: self.request.destinationDirectory,
                        createdItems: []
                    ))
                }
            }
        }
    }

    private func moveOutputsIntoPlace(from temp: URL) throws -> [URL] {
        let fileManager = FileManager.default
        let children = try fileManager.contentsOfDirectory(
            at: temp, includingPropertiesForKeys: nil, options: []
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard !children.isEmpty else {
            throw NSError(domain: "ClipStatsArchive", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "未生成任何压缩文件。"])
        }

        // 若目标目录已有同名产物，对整组输出统一追加序号后缀，避免把分卷拆成不同前缀。
        let suffix = uniqueGroupSuffix(for: children.map(\.lastPathComponent), in: request.destinationDirectory)
        var moved: [URL] = []
        for child in children {
            let finalName = applying(suffix: suffix, to: child.lastPathComponent)
            let target = request.destinationDirectory.appendingPathComponent(finalName)
            try fileManager.moveItem(at: child, to: target)
            moved.append(target)
        }
        return moved
    }

    private func uniqueGroupSuffix(for names: [String], in directory: URL) -> Int? {
        if names.allSatisfy({ !Self.pathExists(directory.appendingPathComponent($0).path) }) {
            return nil
        }
        var index = 2
        while true {
            let ok = names.allSatisfy { name in
                let candidate = applying(suffix: index, to: name)
                return !Self.pathExists(directory.appendingPathComponent(candidate).path)
            }
            if ok { return index }
            index += 1
        }
    }

    private func applying(suffix: Int?, to name: String) -> String {
        guard let suffix else { return name }
        let ext = "." + request.format.fileExtension
        if let range = name.range(of: ext, options: [.caseInsensitive, .backwards]) {
            var copy = name
            copy.insert(contentsOf: " \(suffix)", at: range.lowerBound)
            return copy
        }
        return "\(name) \(suffix)"
    }

    private func finish(_ outcome: ArchiveCompressionOutcome) {
        completed = true
        completion(outcome)
    }

    private func finishFailure(_ message: String) {
        if let tempURL { cleanup(tempURL) }
        finish(ArchiveCompressionOutcome(
            success: false, cancelled: false,
            message: message,
            destination: request.destinationDirectory,
            createdItems: []
        ))
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func cleanupStaleTempDirs(in parent: URL) {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.contentModificationDateKey], options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for child in children where child.lastPathComponent.hasPrefix(".clipstats-compress-") {
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fileManager.removeItem(at: child)
            }
        }
    }

    private static func pathExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }
}
