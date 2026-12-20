import Foundation

enum ArchiveConflictPolicy {
    case overwrite
    case rename
    case skip
}

struct ArchiveExtractionOutcome {
    let success: Bool
    let cancelled: Bool
    let wrongPassword: Bool
    let message: String
    let destination: URL
    let movedItems: [URL]
}

/// 一次解压任务。UI 持有它来取消；所有回调都在主线程。
final class ArchiveExtractionTask {

    private var job: ArchiveJob?
    private var cancelled = false
    private let archive: URL
    private let destination: URL
    private let info: ArchiveInfo
    private let selected: [ArchiveEntry]?
    private let password: String?
    private let conflict: ArchiveConflictPolicy
    private let onEvent: (ArchiveJobEvent) -> Void
    private let completion: (ArchiveExtractionOutcome) -> Void

    private var tempURL: URL?
    let id: UUID
    private var completed = false

    init(id: UUID = UUID(),
         info: ArchiveInfo,
         selected: [ArchiveEntry]?,
         destination: URL,
         password: String?,
         conflict: ArchiveConflictPolicy,
         onEvent: @escaping (ArchiveJobEvent) -> Void,
         completion: @escaping (ArchiveExtractionOutcome) -> Void) {
        self.id = id
        self.info = info
        self.archive = info.url
        self.selected = selected
        self.destination = destination
        self.password = password
        self.conflict = conflict
        self.onEvent = onEvent
        self.completion = completion
    }

    func start() {
        cleanupStaleTempDirs(in: destination)
        guard let sevenZip = ArchiveRunner.sevenZipURL() else {
            finishFailure("未找到解压引擎 7zz，请重新安装 ClipStats。")
            return
        }

        // 临时目录放在目标目录内部：目标可写就一定能建，且与最终落位同卷。
        let temp = destination
            .appendingPathComponent(".clipstats-extract-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temp.path)
        } catch {
            finishFailure("无法创建临时目录：\(error.localizedDescription)")
            return
        }
        tempURL = temp

        let stages: [ArchiveStage]
        let currentDirectory = destination

        switch info.engine {
        case .bsdtarLegacy:
            guard let bsdtar = ArchiveRunner.bsdtarURL() else {
                finishFailure("系统缺少 bsdtar，无法处理非 UTF-8 文件名。")
                return
            }
            var args = ["--options", "hdrcharset=GB18030",
                        "--exclude", "__MACOSX", "--exclude", "._*",
                        "-xvf", archive.path, "-C", temp.path]
            if let selected, !selected.isEmpty {
                args.append("--")
                args.append(contentsOf: selected.map(\.path))
            }
            stages = [ArchiveStage(executable: bsdtar, args: args, stdinText: nil)]

        case .sevenZip:
            if ArchiveFormats.isTarCompressed(archive) {
                let first = ArchiveStage(
                    executable: sevenZip,
                    args: ["x", "-so", "-p", "--", archive.path],
                    stdinText: nil
                )
                var secondArgs = ["x", "-spod", "-si", "-ttar", "-y", "-bsp1", "-bb1", "-aoa",
                                  "-xr!__MACOSX", "-xr!._*", "-o" + temp.path]
                if let selected, !selected.isEmpty {
                    secondArgs.append("--")
                    secondArgs.append(contentsOf: selected.map(\.path))
                }
                stages = [first, ArchiveStage(executable: sevenZip, args: secondArgs, stdinText: nil)]
            } else {
                var args = ["x", "-spod", "-y", "-bsp1", "-bb1", "-aoa",
                            "-xr!__MACOSX", "-xr!._*", "-o" + temp.path]
                var stdinText: String?
                if let password, !password.isEmpty {
                    stdinText = password + "\n"
                } else {
                    args.append("-p")
                }
                args.append("--")
                args.append(archive.path)
                if let selected, !selected.isEmpty {
                    args.append(contentsOf: selected.map(\.path))
                }
                stages = [ArchiveStage(executable: sevenZip, args: args, stdinText: stdinText)]
            }
        }

        let job = ArchiveJob(stages: stages, currentDirectory: currentDirectory)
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

    // MARK: - 结果处理

    private func handle(_ result: ArchiveCommandResult) {
        guard let temp = tempURL else { return }

        if cancelled || result.cancelled {
            cleanup(temp)
            finish(ArchiveExtractionOutcome(
                success: false, cancelled: true, wrongPassword: false,
                message: "已取消。", destination: destination, movedItems: []
            ))
            return
        }

        if result.stageStatuses.count > 1, result.pipelineFailed {
            cleanup(temp)
            finish(ArchiveExtractionOutcome(
                success: false, cancelled: false, wrongPassword: false,
                message: "解压流中断，压缩包可能不完整或已损坏。",
                destination: destination, movedItems: []
            ))
            return
        }

        if result.status > 1 {
            let wrong = result.output.contains("Wrong password")
                || result.output.contains("Data Error in encrypted file")
                || result.output.contains("Cannot open encrypted archive")
            cleanup(temp)
            if wrong {
                finish(ArchiveExtractionOutcome(
                    success: false, cancelled: false, wrongPassword: true,
                    message: "密码错误，请重新输入。", destination: destination, movedItems: []
                ))
            } else {
                finish(ArchiveExtractionOutcome(
                    success: false, cancelled: false, wrongPassword: false,
                    message: ArchiveRunner.friendlyError(from: result),
                    destination: destination, movedItems: []
                ))
            }
            return
        }

        // 成功（退出码 1 = 有警告但已解出大部分内容）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                try? FileManager.default.removeItem(at: temp)
                return
            }
            do {
                let moved = try self.moveIntoPlace(from: temp)
                self.cleanup(temp)
                DispatchQueue.main.async {
                    self.finish(ArchiveExtractionOutcome(
                        success: true, cancelled: false, wrongPassword: false,
                        message: result.status == 1 ? "部分文件有警告，已完成解压。" : "解压完成。",
                        destination: self.destination, movedItems: moved
                    ))
                }
            } catch {
                self.cleanup(temp)
                let nsError = error as NSError
                let message = nsError.domain == "ClipStatsArchive"
                    ? nsError.localizedDescription
                    : "解压完成但写入目标失败：\(error.localizedDescription)"
                DispatchQueue.main.async {
                    self.finish(ArchiveExtractionOutcome(
                        success: false, cancelled: false, wrongPassword: false,
                        message: message,
                        destination: self.destination, movedItems: []
                    ))
                }
            }
        }
    }

    private func finish(_ outcome: ArchiveExtractionOutcome) {
        completed = true
        completion(outcome)
    }

    deinit {
        if !completed {
            job?.cancel()
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    private func finishFailure(_ message: String) {
        if let tempURL { cleanup(tempURL) }
        finish(ArchiveExtractionOutcome(
            success: false, cancelled: false, wrongPassword: false,
            message: message, destination: destination, movedItems: []
        ))
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// 上次崩溃/强杀可能留下临时目录；只清理超过 24 小时的同名前缀目录。
    private func cleanupStaleTempDirs(in parent: URL) {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.contentModificationDateKey], options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for child in children where child.lastPathComponent.hasPrefix(".clipstats-extract-") {
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fileManager.removeItem(at: child)
            }
        }
    }

    // MARK: - 落位

    private func moveIntoPlace(from temp: URL) throws -> [URL] {
        removeAppleMetadata(in: temp)
        try validateExtractedTree(at: temp)
        let quarantine = ArchiveQuarantine.value(of: archive.path)
        let children = try FileManager.default.contentsOfDirectory(
            at: temp, includingPropertiesForKeys: [.isDirectoryKey], options: []
        )
        var moved: [URL] = []
        for child in children {
            if let quarantine {
                ArchiveQuarantine.apply(quarantine, to: child)
            }
            let target = destination.appendingPathComponent(child.lastPathComponent)
            if let final = try moveItem(child, to: target, policy: conflict, topLevel: true) {
                moved.append(final)
            }
        }
        return moved
    }

    /// 返回最终落位路径；skip 时返回 nil。
    private func moveItem(_ source: URL, to target: URL, policy: ArchiveConflictPolicy, topLevel: Bool) throws -> URL? {
        let fileManager = FileManager.default
        let exists = Self.pathExists(target.path)
        if !exists {
            try fileManager.moveItem(at: source, to: target)
            return target
        }

        let sourceIsDir = Self.isRealDirectory(source.path)
        let targetIsDir = Self.isRealDirectory(target.path)

        switch policy {
        case .skip:
            if sourceIsDir && targetIsDir {
                let children = try fileManager.contentsOfDirectory(
                    at: source, includingPropertiesForKeys: nil, options: []
                )
                var movedAny = false
                for child in children {
                    if try moveItem(child, to: target.appendingPathComponent(child.lastPathComponent),
                                    policy: .skip, topLevel: false) != nil {
                        movedAny = true
                    }
                }
                try? fileManager.removeItem(at: source)
                return movedAny ? target : nil
            }
            try? fileManager.removeItem(at: source)
            return nil

        case .overwrite:
            if sourceIsDir && targetIsDir {
                let children = try fileManager.contentsOfDirectory(
                    at: source, includingPropertiesForKeys: [.isDirectoryKey], options: []
                )
                for child in children {
                    _ = try moveItem(child, to: target.appendingPathComponent(child.lastPathComponent),
                                     policy: .overwrite, topLevel: false)
                }
                try? fileManager.removeItem(at: source)
                return target
            }
            if !targetIsDir {
                do {
                    _ = try fileManager.replaceItemAt(target, withItemAt: source)
                    return target
                } catch {
                    // 极少数卷/符号链接不支持原子替换，退回删除 + 移动。
                }
            }
            try? fileManager.removeItem(at: target)
            try fileManager.moveItem(at: source, to: target)
            return target

        case .rename:
            // 顶层整个改名；嵌套文件逐个改名，避免把合并目录拆散。
            let renamed = uniqueURL(for: target, isDirectory: sourceIsDir)
            try fileManager.moveItem(at: source, to: renamed)
            return renamed
        }
    }

    private func uniqueURL(for url: URL, isDirectory: Bool) -> URL {
        guard Self.pathExists(url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = isDirectory ? "" : url.pathExtension
        let base = isDirectory
            ? url.lastPathComponent
            : (url.deletingPathExtension().lastPathComponent)
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(name)
            if !Self.pathExists(candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private func removeAppleMetadata(in root: URL) {
        let fileManager = FileManager.default
        func walk(_ path: String) {
            let children = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []
            for child in children {
                let childPath = (path as NSString).appendingPathComponent(child)
                if child == "__MACOSX" || child.hasPrefix("._") {
                    try? fileManager.removeItem(atPath: childPath)
                    continue
                }
                var info = stat()
                if lstat(childPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                    walk(childPath)
                }
            }
        }
        walk(root.path)
    }

    /// 防御性检查：拒绝绝对符号链接、以及指向临时目录之外的相对符号链接。
    /// 7zz 已经会消毒路径，但 GBK 兜底的 bsdtar 路径值得再查一遍。
    private func validateExtractedTree(at root: URL) throws {
        let fileManager = FileManager.default
        let rootPath = root.standardizedFileURL.path
        func walk(_ path: String) throws {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                throw NSError(domain: "ClipStatsArchive", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "无法读取解压结果：\(path)"])
            }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                let target = try fileManager.destinationOfSymbolicLink(atPath: path)
                if target.hasPrefix("/") {
                    let targetPath = URL(fileURLWithPath: target).standardizedFileURL.path
                    guard targetPath == rootPath || targetPath.hasPrefix(rootPath + "/") else {
                        throw NSError(domain: "ClipStatsArchive", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "压缩包包含指向外部的绝对符号链接，已拒绝解压。"])
                    }
                    // 7zz 会把绝对链接改写到临时目录内；移动后临时目录消失，改写为相对路径。
                    let base = URL(fileURLWithPath: path).deletingLastPathComponent()
                    let relative = Self.relativePath(from: base, to: URL(fileURLWithPath: targetPath))
                    try? fileManager.removeItem(atPath: path)
                    try fileManager.createSymbolicLink(atPath: path, withDestinationPath: relative)
                    return
                }
                let resolved = URL(fileURLWithPath: path)
                    .deletingLastPathComponent()
                    .appendingPathComponent(target)
                    .standardizedFileURL
                    .path
                guard resolved == rootPath || resolved.hasPrefix(rootPath + "/") else {
                    throw NSError(domain: "ClipStatsArchive", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "压缩包包含指向外部的符号链接，已拒绝解压。"])
                }
                return
            }
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return }
            let children = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []
            for child in children {
                try walk((path as NSString).appendingPathComponent(child))
            }
        }
        try walk(rootPath)
    }

    // MARK: - 冲突预检

    static func conflictingTopLevelNames(info: ArchiveInfo,
                                         selected: [ArchiveEntry]?,
                                         destination: URL) -> [String] {
        var names: [String] = []
        var seen = Set<String>()

        if let selected {
            // 选择性解压按实际条目判断，避免父目录存在就误报冲突。
            for entry in selected {
                let path = entry.displayPath
                guard !path.isEmpty, seen.insert(path).inserted else { continue }
                if pathExists(destination.appendingPathComponent(path).path) {
                    names.append(path)
                }
            }
            return names
        }

        for entry in info.entries {
            let components = entry.displayPath.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = components.first else { continue }
            let name = String(first)
            guard seen.insert(name).inserted else { continue }
            if pathExists(destination.appendingPathComponent(name).path) {
                names.append(name)
            }
        }
        return names
    }

    static func estimatedSize(info: ArchiveInfo, selected: [ArchiveEntry]?) -> Int64 {
        let entries = selected ?? info.entries
        return entries.reduce(0) { $0.saturatingAdd(max(0, $1.size)) }
    }

    private static func relativePath(from base: URL, to target: URL) -> String {
        let baseComponents = base.standardizedFileURL.pathComponents
        let targetComponents = target.standardizedFileURL.pathComponents
        var common = 0
        while common < min(baseComponents.count, targetComponents.count),
              baseComponents[common] == targetComponents[common] {
            common += 1
        }
        var result = Array(repeating: "..", count: baseComponents.count - common)
        result.append(contentsOf: targetComponents[common...])
        return result.isEmpty ? "." : result.joined(separator: "/")
    }

    private static func pathExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func isRealDirectory(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
    }
}
