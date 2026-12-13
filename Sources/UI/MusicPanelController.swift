import AppKit
import SwiftUI

private final class MusicPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// 音乐播放器浮窗：结构与剪贴板 / 翻译面板一致，额外处理空格播放和方向键快进快退。
final class MusicPanelController: NSObject, NSWindowDelegate {
    let model: MusicPanelModel

    private let store: SettingsStore
    private var panel: MusicPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var panelHeight: CGFloat

    var onVisibilityChange: ((Bool) -> Void)?

    private let panelWidth: CGFloat = MusicPanelView.panelWidth

    init(store: SettingsStore = .shared,
         player: MusicPlayer,
         library: MusicLibrary = .shared) {
        self.store = store
        self.model = MusicPanelModel(store: store, player: player, library: library)
        self.panelHeight = CGFloat(store.settings.musicPanelHeight)
        super.init()
        model.onRequestClose = { [weak self] in self?.hide() }
        model.onPickerDismissed = { [weak self] in
            self?.panel?.makeKeyAndOrderFront(nil)
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }
    var panelContentView: NSView? { panel?.contentView }

    func show(anchor: NSRect) {
        model.prepareForPresentation()

        let panel = ensurePanel()
        panel.appearance = store.settings.interfaceAppearance.nsAppearance

        let size = NSSize(width: panelWidth, height: panelHeight)
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 8)
        let screen = NSScreen.screens.first {
            $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY))
        } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            origin.x = min(max(visible.minX + 8, origin.x), visible.maxX - size.width - 8)
            if origin.y < visible.minY + 8 {
                origin.y = anchor.maxY + 8
            }
            // 高面板在小屏 / 外接屏上也要压在可见区域内，不能被顶到菜单栏上方
            origin.y = max(visible.minY + 8, min(origin.y, visible.maxY - size.height - 8))
        }
        panel.setFrameOrigin(origin)
        panel.invalidateShadow()

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        PanelPresentation.present(panel)
        installMonitors()
        onVisibilityChange?(true)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel?.isVisible == true else { return }
            self.panel?.invalidateShadow()
        }
    }

    func hide() {
        model.flushVolume()
        model.clearHover()
        guard let panel, panel.isVisible else { return }
        removeMonitors()
        onVisibilityChange?(false)
        PanelPresentation.dismiss(panel)
    }

    func toggle(anchor: NSRect) {
        if isVisible {
            hide()
        } else {
            show(anchor: anchor)
        }
    }

    func applyAppearance(_ mode: InterfaceAppearance) {
        panel?.appearance = mode.nsAppearance
    }

    func applyHeight(_ height: CGFloat) {
        panelHeight = height
        model.panelHeight = height
        panel?.setContentSize(NSSize(width: panelWidth, height: height))
        panel?.invalidateShadow()
    }

    private func ensurePanel() -> MusicPanel {
        if let panel { return panel }

        let size = NSSize(width: panelWidth, height: panelHeight)
        let panel = MusicPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.hide() }

        model.panelHeight = panelHeight
        let hosting = NSHostingController(rootView: MusicPanelView(model: model, store: store))
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        // 裁成和玻璃一致的圆角，否则系统玻璃的阴影会被窗口矩形切出直角黑边
        hosting.view.layer?.cornerRadius = 20
        hosting.view.layer?.masksToBounds = true
        hosting.view.frame = NSRect(origin: .zero, size: size)
        panel.contentViewController = hosting
        panel.setContentSize(size)
        panel.invalidateShadow()
        self.panel = panel
        return panel
    }

    private func installMonitors() {
        removeMonitors()

        // 点击其它 App 时收起；在自己的窗口之间切换（例如选择文件夹）不收起
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }

            if event.keyCode == 53 { // ESC
                self.hide()
                return nil
            }

            // 搜索框获得焦点时，空格和方向键交给输入框
            let editing = self.panel?.firstResponder is NSTextView
            guard !editing else { return event }

            switch event.keyCode {
            case 49: // Space
                self.model.togglePlay()
                return nil
            case 123: // ←
                self.model.seek(by: -5)
                return nil
            case 124: // →
                self.model.seek(by: 5)
                return nil
            default:
                return event
            }
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // 系统模态面板（NSOpenPanel 选文件夹）会抢走 key window，此时不要收起播放器
        if NSApp.modalWindow != nil || model.isPresentingPicker { return }
        hide()
    }
}
