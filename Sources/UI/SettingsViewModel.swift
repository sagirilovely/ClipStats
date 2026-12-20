import Foundation
import Combine
import AppKit

enum SettingsTab: String, CaseIterable, Identifiable {
    case statusBar = "状态栏"
    case appearance = "外观"
    case sampling = "刷新频率"
    case clipboard = "剪贴板"
    case hotkey = "快捷键"
    case integration = "集成"
    case about = "关于"
    var id: String { rawValue }

    var key: String {
        switch self {
        case .statusBar: return "statusbar"
        case .appearance: return "appearance"
        case .sampling: return "sampling"
        case .clipboard: return "clipboard"
        case .hotkey: return "hotkey"
        case .integration: return "integration"
        case .about: return "about"
        }
    }

    var icon: String {
        switch self {
        case .statusBar: return "menubar.rectangle"
        case .appearance: return "paintpalette.fill"
        case .sampling: return "gauge.with.needle.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .hotkey: return "command"
        case .integration: return "puzzlepiece.extension.fill"
        case .about: return "info.circle.fill"
        }
    }
}

/// 设置界面的临时状态（避免使用 @State —— 它依赖仅 Xcode 分发的宏插件）
final class SettingsViewModel: ObservableObject {
    @Published var tab: SettingsTab = .statusBar
    @Published var recordingSlot: HotKeySlot? = nil
    @Published var hotKeyConflictMessage: String? = nil
    @Published var clipboardCount = 0
    @Published var screenRecordingGranted = ScreenCaptureEngine.hasPermission()

    private var keyMonitor: Any?

    deinit {
        stopRecording()
    }

    func refreshCount() {
        clipboardCount = ClipboardStore.shared.count()
    }

    func refreshScreenRecordingPermission() {
        screenRecordingGranted = ScreenCaptureEngine.hasPermission()
    }

    func hotKey(for slot: HotKeySlot, in settings: AppSettings) -> HotKeyConfig? {
        switch slot {
        case .clipboardPanel: return settings.hotKey
        case .screenshot: return settings.screenshotHotKey
        case .pinClipboard: return settings.pinClipboardHotKey
        }
    }

    /// 统一的快捷键写入入口：录制与「恢复默认」均走同一套冲突拦截
    @discardableResult
    func setHotKey(_ config: HotKeyConfig?, for slot: HotKeySlot, in store: SettingsStore) -> Bool {
        if let config {
            for other in HotKeySlot.allCases where other != slot {
                if let existing = hotKey(for: other, in: store.settings),
                   existing.keyCode == config.keyCode,
                   existing.modifiers == config.modifiers {
                    hotKeyConflictMessage = "「\(config.display)」已被「\(other.title)」占用，请换一个组合键。"
                    return false
                }
            }
        }
        hotKeyConflictMessage = nil
        store.set {
            switch slot {
            case .clipboardPanel: $0.hotKey = config
            case .screenshot: $0.screenshotHotKey = config
            case .pinClipboard: $0.pinClipboardHotKey = config
            }
        }
        return true
    }

    func startRecording(slot: HotKeySlot, store: SettingsStore) {
        stopRecording()
        hotKeyConflictMessage = nil
        recordingSlot = slot
        // 录制期间暂停 Carbon 全局热键，避免按到当前已绑定的热键直接触发截图/面板
        GlobalHotKeyManager.shared.suspend()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Esc
                self.stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !flags.isEmpty else { return nil }
            let config = HotKeyConfig(
                keyCode: UInt32(event.keyCode),
                modifiers: KeyCodeText.carbonModifiers(flags),
                display: KeyCodeText.display(keyCode: event.keyCode, modifiers: flags)
            )
            _ = self.setHotKey(config, for: slot, in: store)
            self.stopRecording()
            return nil
        }
    }

    func stopRecording() {
        let wasRecording = recordingSlot != nil || keyMonitor != nil
        recordingSlot = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if wasRecording {
            GlobalHotKeyManager.shared.resume()
        }
    }
}
