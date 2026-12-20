import AppKit
import Carbon.HIToolbox

/// 全局快捷键槽位：每个功能拥有独立的 Carbon EventHotKeyID，无需辅助功能授权。
enum HotKeySlot: UInt32, CaseIterable, Identifiable {
    case clipboardPanel = 1
    case screenshot = 2
    case pinClipboard = 3

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .clipboardPanel: return "呼出全局剪贴板面板"
        case .screenshot: return "区域截图"
        case .pinClipboard: return "将剪贴板图片钉到屏幕"
        }
    }
}

/// 基于 Carbon RegisterEventHotKey 的多槽位全局快捷键管理器，无需辅助功能授权。
final class GlobalHotKeyManager {
    static let shared = GlobalHotKeyManager()

    private static let signature: OSType = 0x43534B59 // 'CSKY'

    private var hotKeyRefs: [HotKeySlot: EventHotKeyRef] = [:]
    private var configs: [HotKeySlot: HotKeyConfig] = [:]
    private var actions: [HotKeySlot: () -> Void] = [:]
    private var eventHandler: EventHandlerRef?
    private var suspended = false

    private init() {}

    /// 注册单个槽位的全局快捷键；传 nil 表示仅取消该槽位。
    @discardableResult
    func register(_ config: HotKeyConfig?, for slot: HotKeySlot = .clipboardPanel, action: @escaping () -> Void) -> Bool {
        unregister(slot: slot)
        actions[slot] = action
        guard let config, config.modifiers != 0 else { return true }
        configs[slot] = config

        // 若正处于录制快捷键暂停期，只保存配置，待 resume() 时统一恢复注册
        if suspended { return true }

        return registerCarbonHotKey(config, for: slot)
    }

    /// 录制快捷键时暂时挂起 Carbon 全局拦截，避免按到已绑定热键直接触发截图/面板
    func suspend() {
        guard !suspended else { return }
        suspended = true
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    /// 结束录制后恢复所有已配置的全局快捷键
    func resume() {
        guard suspended else { return }
        suspended = false
        for (slot, config) in configs {
            _ = registerCarbonHotKey(config, for: slot)
        }
    }

    private func registerCarbonHotKey(_ config: HotKeyConfig, for slot: HotKeySlot) -> Bool {
        ensureEventHandlerInstalled()
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: slot.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            config.keyCode,
            config.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[slot] = ref
            return true
        } else {
            NSLog("ClipStats: register hotkey failed for slot \(slot.rawValue) (\(config.display)): \(status)")
            return false
        }
    }

    func unregister(slot: HotKeySlot) {
        if let ref = hotKeyRefs.removeValue(forKey: slot) {
            UnregisterEventHotKey(ref)
        }
        configs.removeValue(forKey: slot)
        actions.removeValue(forKey: slot)
    }

    func unregister() {
        unregisterAll()
    }

    func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        configs.removeAll()
        actions.removeAll()
        suspended = false
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    private func ensureEventHandlerInstalled() {
        guard eventHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == GlobalHotKeyManager.signature,
                  let slot = HotKeySlot(rawValue: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                manager.actions[slot]?()
            }
            return noErr
        }, 1, &eventType, selfPtr, &eventHandler)
    }
}

// MARK: - 按键显示

enum KeyCodeText {
    private static let special: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 105: "F13",
        118: "F4", 120: "F2", 122: "F1",
        115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static func display(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        text += key(for: keyCode)
        return text
    }

    static func key(for keyCode: UInt16) -> String {
        if let name = special[keyCode] { return name }
        // 用当前键盘布局把虚拟键码翻译成字符
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "Key\(keyCode)"
        }
        let data = Unmanaged<CFData>.fromOpaque(layoutData).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeyState, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "Key\(keyCode)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}
