import AppKit

/// 解压功能的总协调器：接收访达 URL、探测密码、打开浏览窗口、选择目标、跑任务。
final class ArchiveCoordinator {

    static let shared = ArchiveCoordinator()

    enum Action {
        case browse
        case extract
    }

    private var pending: [(URL, Action)] = []
    private var requests: [(URL, Action)] = []
    private var ready = false
    private var draining = false
    private var recentRequests: [String: Date] = [:]
    private var passwords: [String: String] = [:]
    private var browser: ArchiveBrowserWindowController?
    private var progress: ArchiveProgressPanelController?
    private var task: ArchiveExtractionTask?
    private var activeTaskID: UUID?

    private init() {}

    // MARK: - 生命周期

    func markReady() {
        ready = true
        requests.append(contentsOf: pending)
        pending.removeAll()
        DispatchQueue.main.async { [weak self] in self?.drain() }
    }

    func handleArchive(path: String, action: Action) {
        guard path.hasPrefix("/") else { return }
        let actionKey = action == .browse ? "browse" : "extract"
        let key = actionKey + ":" + path
        if let last = recentRequests[key], Date().timeIntervalSince(last) < 1.0 {
            return
        }
        recentRequests[key] = Date()
        if recentRequests.count > 40 {
            let cutoff = Date().addingTimeInterval(-10)
            recentRequests = recentRequests.filter { $0.value > cutoff }
        }
        let url = URL(fileURLWithPath: path)
        guard ArchiveFormats.isArchive(url) else {
            showError("无法解压", "「\(url.lastPathComponent)」不是受支持的压缩包。")
            return
        }
        if ready {
            requests.append((url, action))
            drain()
        } else {
            pending.append((url, action))
        }
    }

    func cancelAll() {
        requests.removeAll()
        pending.removeAll()
        task?.cancel()
        task = nil
        activeTaskID = nil
        progress?.hide()
        progress = nil
    }

    func applyAppearance(_ mode: InterfaceAppearance) {
        browser?.applyAppearance(mode)
    }

    var browserContentView: NSView? { browser?.contentView }
    var progressContentView: NSView? { progress?.contentView }

    func debugBrowse(path: String) {
        browse(url: URL(fileURLWithPath: path))
    }

    func debugExtract(path: String, destination: String, password: String? = nil) {
        let url = URL(fileURLWithPath: path)
        if let password, !password.isEmpty {
            passwords[url.standardizedFileURL.path] = password
        }
        guard let info = prepare(url: url) else { return }
        let dest = URL(fileURLWithPath: destination, isDirectory: true)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        run(info: info, selected: nil, destination: dest, password: password, policy: .overwrite)
    }

    // MARK: - 入口

    private func drain() {
        guard ready, !draining, task == nil, !requests.isEmpty else { return }
        draining = true
        let (url, action) = requests.removeFirst()
        process(url: url, action: action)
        draining = false
        if !requests.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.drain() }
        }
    }

    private func process(url: URL, action: Action) {
        switch action {
        case .browse:
            browse(url: url)
        case .extract:
            extractAll(url: url)
        }
    }

    func browse(url: URL) {
        guard let info = prepare(url: url) else { return }
        showBrowser(info: info)
    }

    func extractAll(url: URL) {
        guard let info = prepare(url: url) else { return }
        extract(info: info, selected: nil)
    }

    // MARK: - 探测与密码

    private func prepare(url: URL) -> ArchiveInfo? {
        let archive = ArchiveFormats.firstVolume(for: url) ?? url
        guard FileManager.default.fileExists(atPath: archive.path) else {
            if let volume = ArchiveFormats.volumeInfo(url), volume.index > 1 {
                showError("缺少分卷", "这个压缩包从第 2 卷开始，找不到第一卷：\(volume.first.lastPathComponent)。\n请把同一组的所有分卷放在同一个文件夹里。")
            } else {
                showError("找不到压缩包", "文件不存在：\(url.path)")
            }
            return nil
        }

        if let volume = ArchiveFormats.volumeInfo(url),
           volume.index > 1,
           volume.first.standardizedFileURL.path == url.standardizedFileURL.path {
            showError("缺少分卷", "这个压缩包从第 \(volume.index) 卷开始，但同目录下找不到第一卷：\(volume.first.lastPathComponent)。\n请把同一组的所有分卷放在同一个文件夹里。")
            return nil
        }
        let ext = url.pathExtension.lowercased()
        if ext.range(of: #"^z\d{2,}$"#, options: .regularExpression) != nil {
            let base = url.deletingPathExtension().lastPathComponent
            let first = url.deletingLastPathComponent().appendingPathComponent("\(base).z01")
            if !FileManager.default.fileExists(atPath: first.path) {
                showError("缺少分卷", "这个 ZIP 分卷从第 \(ext) 卷开始，但找不到第一卷：\(first.lastPathComponent)。")
                return nil
            }
        }
        if ArchiveFormats.isRAR(archive),
           archive.pathExtension.lowercased() != "rar",
           !FileManager.default.fileExists(atPath: archive.deletingPathExtension().appendingPathExtension("rar").path) {
            showError("缺少分卷", "这个 RAR 压缩包从后续分卷开始，但找不到第一卷：\(archive.deletingPathExtension().lastPathComponent).rar。")
            return nil
        }

        let key = archive.standardizedFileURL.path
        var password = passwords[key]
        var headersEncrypted = false

        while true {
            switch ArchiveProbe.probe(url: archive,
                                      password: password,
                                      assumeHeadersEncrypted: headersEncrypted) {
            case .ok(let info):
                if let password, !password.isEmpty {
                    passwords[key] = password
                }
                if info.legacyEncoding && (info.hasEncryptedEntries || info.volumes > 1) {
                    showError(
                        "暂不支持这种组合",
                        "检测到压缩包使用非 UTF-8 文件名，同时又是加密或分卷格式，当前版本无法安全地还原文件名。\n\n可以先用其他解压工具打开；纯 GBK 的 ZIP / RAR 我们会在后续版本补齐。"
                    )
                    return nil
                }
                if info.legacyEncoding && info.engine == .sevenZip {
                    // 兼容解压器也还原不了（例如 CP1252 老包）：不硬拒绝，只提示可能乱码。
                    FinderHUD.showFailure("文件名编码可能不是 UTF-8，解压后可能出现乱码")
                }
                if info.hasUnsafePaths {
                    showError(
                        "已拒绝解压",
                        "压缩包里含有指向目标文件夹之外的路径（../ 或绝对路径）。出于安全考虑，本次解压已取消。"
                    )
                    return nil
                }
                return info

            case .needsPassword:
                headersEncrypted = true
                guard let entered = askPassword(archive: archive, wrong: false) else { return nil }
                password = entered

            case .wrongPassword:
                guard let entered = askPassword(archive: archive, wrong: true) else { return nil }
                password = entered

            case .failure(let message):
                showError("无法打开压缩包", message)
                return nil
            }
        }
    }

    // MARK: - 浏览

    private func showBrowser(info: ArchiveInfo) {
        browser?.hide()
        let controller = ArchiveBrowserWindowController()
        controller.onClose = { [weak self] in self?.browser = nil }
        browser = controller
        controller.show(
            info: info,
            onExtractAll: { [weak self] in
                self?.extract(info: info, selected: nil)
            },
            onExtractSelected: { [weak self] selected in
                self?.extract(info: info, selected: selected)
            }
        )
    }

    // MARK: - 解压

    private func extract(info: ArchiveInfo, selected: [ArchiveEntry]?) {
        guard let destination = chooseDestination(for: info.url) else { return }

        let conflicts = ArchiveExtractionTask.conflictingTopLevelNames(
            info: info, selected: selected, destination: destination
        )
        let policy: ArchiveConflictPolicy
        if conflicts.isEmpty {
            policy = .overwrite
        } else {
            guard let chosen = askConflict(names: conflicts) else { return }
            policy = chosen
        }

        var password = passwords[info.url.standardizedFileURL.path]
        if info.hasEncryptedEntries && password == nil {
            guard let entered = askPassword(archive: info.url, wrong: false) else { return }
            password = entered
            passwords[info.url.standardizedFileURL.path] = entered
        }

        let needed = ArchiveExtractionTask.estimatedSize(info: info, selected: selected)
        if needed > 0, !hasEnoughSpace(destination: destination, needed: needed) {
            showError("磁盘空间不足", "解压后大约需要 \(Fmt.bytes(Double(needed)))，目标磁盘剩余空间不够。")
            return
        }

        if task != nil {
            task?.cancel()
            task = nil
        }
        activeTaskID = nil
        run(info: info, selected: selected, destination: destination,
            password: password, policy: policy)
    }

    private func run(info: ArchiveInfo, selected: [ArchiveEntry]?, destination: URL,
                     password: String?, policy: ArchiveConflictPolicy) {
        progress?.hide()
        let progress = ArchiveProgressPanelController()
        self.progress = progress
        progress.onCancel = { [weak self] in
            self?.task?.cancel()
        }
        progress.begin(title: "正在解压 " + info.displayName)

        var currentFraction = 0.0
        let taskID = UUID()
        let task = ArchiveExtractionTask(
            id: taskID,
            info: info,
            selected: selected,
            destination: destination,
            password: password,
            conflict: policy,
            onEvent: { [weak progress] event in
                switch event.kind {
                case .progress(let percent):
                    currentFraction = Double(percent) / 100.0
                    progress?.update(fraction: currentFraction)
                case .file(let name):
                    progress?.update(fraction: currentFraction,
                                     detail: (name as NSString).lastPathComponent)
                }
            },
            completion: { [weak self] outcome in
                self?.handle(outcome, info: info, selected: selected,
                             destination: destination, policy: policy, taskID: taskID)
            }
        )
        self.task = task
        self.activeTaskID = task.id
        task.start()
    }

    private func handle(_ outcome: ArchiveExtractionOutcome,
                        info: ArchiveInfo,
                        selected: [ArchiveEntry]?,
                        destination: URL,
                        policy: ArchiveConflictPolicy,
                        taskID: UUID) {
        guard taskID == activeTaskID else { return }
        task = nil
        activeTaskID = nil

        defer { DispatchQueue.main.async { [weak self] in self?.drain() } }

        if outcome.success {
            progress?.finish(success: true, message: outcome.message)
            FinderHUD.showSuccess("已解压到 " + destination.lastPathComponent)
            if !outcome.movedItems.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    NSWorkspace.shared.activateFileViewerSelecting(outcome.movedItems)
                }
            }
            return
        }

        if outcome.wrongPassword {
            progress?.finish(success: false, message: outcome.message)
            guard let entered = askPassword(archive: info.url, wrong: true) else {
                FinderHUD.showInfo("已取消解压")
                return
            }
            passwords[info.url.standardizedFileURL.path] = entered
            run(info: info, selected: selected, destination: destination,
                password: entered, policy: policy)
            return
        }

        if outcome.cancelled {
            progress?.finish(success: false, message: outcome.message, cancelled: true)
            FinderHUD.showInfo("已取消解压")
            return
        }

        progress?.finish(success: false, message: outcome.message)
        showError("解压失败", outcome.message)
    }

    // MARK: - 选择目标

    private func chooseDestination(for archive: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = archive.deletingLastPathComponent()
        panel.prompt = "解压到这里"
        panel.message = "选择「\(archive.lastPathComponent)」的解压目标文件夹"
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func hasEnoughSpace(destination: URL, needed: Int64) -> Bool {
        guard let values = try? destination.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ), let available = values.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        guard available > needed else { return false }
        return available - needed > 32 * 1024 * 1024
    }

    // MARK: - 对话框

    private func askPassword(archive: URL, wrong: Bool) -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = wrong ? "密码错误，请重试" : "输入压缩包密码"
        alert.informativeText = wrong
            ? "「\(archive.lastPathComponent)」的密码不正确。\n密码仅用于本次解压，不会保存到磁盘。\n支持中文密码；输入法候选框没有出现时，点一下输入框再试。"
            : "「\(archive.lastPathComponent)」已加密。\n密码仅用于本次解压，不会保存到磁盘。\n支持中文密码；输入法候选框没有出现时，点一下输入框再试。"
        alert.addButton(withTitle: "解压")
        alert.addButton(withTitle: "取消")

        let input = PasswordInputView(frame: NSRect(x: 0, y: 0, width: 300, height: 58))
        alert.accessoryView = input
        alert.window.initialFirstResponder = input.textField
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { input.focus() }
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        return input.password
    }

    private func askConflict(names: [String]) -> ArchiveConflictPolicy? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "目标文件夹里已有同名项目"
        let shown = names.prefix(6).map { "· " + $0 }.joined(separator: "\n")
        let more = names.count > 6 ? "\n…以及另外 \(names.count - 6) 项" : ""
        alert.informativeText = shown + more + "\n\n请选择处理方式："
        alert.addButton(withTitle: "覆盖")
        alert.addButton(withTitle: "自动重命名")
        alert.addButton(withTitle: "跳过")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .overwrite
        case .alertSecondButtonReturn: return .rename
        case .alertThirdButtonReturn: return .skip
        default: return nil
        }
    }

    private func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
