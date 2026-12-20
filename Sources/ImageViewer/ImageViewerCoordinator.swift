import AppKit
import UniformTypeIdentifiers

/// 高性能图片查看器总协调器：
/// - 默认多窗口独立打开（方便多图对比），支持设置切换为单窗口复用；
/// - 有看图窗口打开时临时切换为 `.regular`（显示 Dock 图标支持 ⌘Tab），全部关闭后自动恢复纯菜单栏 `.accessory`；
/// - 处理冷启动 URL 排队与默认看图应用注册。
final class ImageViewerCoordinator {

    static let shared = ImageViewerCoordinator()

    private var ready = false
    private var pending: [URL] = []
    private var controllers: [ImageViewerWindowController] = []
    private var dockElevated = false
    private var recentOpens: [String: Date] = [:]

    private init() {}

    // MARK: - 生命周期

    func markReady() {
        ready = true
        let queued = pending
        pending.removeAll()
        if !queued.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.open(urls: queued)
            }
        }
    }

    func open(paths: [String]) {
        let urls = paths
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: $0) }
        open(urls: urls)
    }

    private static let maxBatchWindows = 12

    func open(urls: [URL]) {
        let valid = urls.filter { url in
            guard url.isFileURL, ImageFormats.isSupported(url) else { return false }
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !valid.isEmpty else { return }

        if !ready {
            pending.append(contentsOf: valid)
            return
        }

        let singleWindow = SettingsStore.shared.settings.imageViewerSingleWindow
        let now = Date()

        // 单窗口模式下一次打开多张图时只加载最后一张（可用 ←/→ 浏览同目录），避免 N 次无意义连续解码
        let targets: [URL]
        if singleWindow {
            targets = [valid.last!]
        } else if valid.count > Self.maxBatchWindows {
            targets = Array(valid.prefix(Self.maxBatchWindows))
            FinderHUD.showInfo("一次最多打开 \(Self.maxBatchWindows) 个独立窗口，其余图片可用 ←/→ 切换")
        } else {
            targets = valid
        }

        for url in targets {
            let key = url.standardizedFileURL.path
            if let last = recentOpens[key], now.timeIntervalSince(last) < 0.4 {
                continue
            }
            recentOpens[key] = now

            if singleWindow, let existing = controllers.last {
                elevateDockIfNeeded()
                existing.show()
                if existing.currentURL.standardizedFileURL.path != key {
                    guard existing.canCloseSafely() else { continue }
                    existing.open(url: url, scanNeighbors: true)
                }
                continue
            }

            if let existing = controllers.first(where: { $0.currentURL.standardizedFileURL.path == key }) {
                elevateDockIfNeeded()
                existing.show()
                continue
            }

            let previousFrame = controllers.last?.frame
            let controller = ImageViewerWindowController(url: url)
            controller.onClose = { [weak self] closed in
                self?.handleWindowClosed(closed)
            }
            controllers.append(controller)
            elevateDockIfNeeded()
            controller.show(cascadeFrom: previousFrame)
        }

        if recentOpens.count > 40 {
            let cutoff = now.addingTimeInterval(-10)
            recentOpens = recentOpens.filter { $0.value > cutoff }
        }
    }

    /// 退出前确认是否存在未保存的标注/旋转，防止 ⌘Q 静默丢弃修改。
    func confirmCloseAll() -> Bool {
        for controller in controllers {
            controller.show()
            if !controller.canCloseSafely() {
                return false
            }
        }
        return true
    }

    func closeAll() {
        let copy = controllers
        controllers.removeAll()
        for controller in copy {
            controller.onClose = nil
            controller.closeWindow()
        }
        restoreAccessoryPolicyIfNeeded()
    }

    func applyAppearance(_ mode: InterfaceAppearance) {
        for controller in controllers {
            controller.applyAppearance(mode)
        }
    }

    // MARK: - 默认看图应用注册

    static let defaultViewerTypes: [UTType] = {
        var list: [UTType] = [
            .jpeg, .png, .heic, .heif, .webP, .gif, .tiff, .bmp, .svg, .ico, .icns,
        ]
        if let avif = UTType("public.avif") { list.append(avif) }
        if let raw = UTType("public.camera-raw-image") { list.append(raw) }
        return list
    }()

    func setAsDefaultImageViewer(completion: @escaping (Int, Int) -> Void) {
        let appURL = Bundle.main.bundleURL
        let types = Self.defaultViewerTypes
        let group = DispatchGroup()
        let lock = NSLock()
        var succeeded = 0

        for type in types {
            group.enter()
            NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type) { error in
                if error == nil {
                    lock.lock()
                    succeeded += 1
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            completion(succeeded, types.count)
        }
    }

    // MARK: - 临时 Dock 图标管理

    private func handleWindowClosed(_ controller: ImageViewerWindowController) {
        controllers.removeAll { $0.id == controller.id }
        if controllers.isEmpty {
            restoreAccessoryPolicyIfNeeded()
        }
    }

    private func elevateDockIfNeeded() {
        ensureMainMenu()
        if !dockElevated {
            dockElevated = true
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func restoreAccessoryPolicyIfNeeded() {
        guard dockElevated, controllers.isEmpty else { return }
        dockElevated = false
        let hadOtherVisibleWindow = NSApp.windows.contains {
            $0.isVisible && $0.canBecomeMain && !($0 is NSPanel)
        }
        NSApp.setActivationPolicy(.accessory)
        if hadOtherVisibleWindow {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func ensureMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "ClipStats")
        appMenu.addItem(withTitle: "隐藏 ClipStats", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 ClipStats", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }
}
