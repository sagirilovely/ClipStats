import AppKit

/// 密码输入控件。
///
/// `NSSecureTextField` 会启用 Secure Input 并限制输入法，中文/日文等 IME 无法正常组词。
/// 这里改用普通 `NSTextField`（输入法可用），默认把文字颜色设为透明，只显示「●」数量；
/// 需要核对时勾选「显示密码」即可看见明文。
final class PasswordInputView: NSView {

    let textField = NSTextField(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "")
    private let revealButton = NSButton(checkboxWithTitle: "显示密码", target: nil, action: nil)
    private var observer: NSObjectProtocol?

    var password: String { textField.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        textField.frame = NSRect(x: 0, y: 30, width: frameRect.width, height: 26)
        textField.autoresizingMask = [.width]
        textField.placeholderString = "密码"
        textField.font = .systemFont(ofSize: 13)
        textField.bezelStyle = .roundedBezel
        textField.focusRingType = .default
        addSubview(textField)

        statusLabel.frame = NSRect(x: 0, y: 9, width: frameRect.width - 96, height: 16)
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        addSubview(statusLabel)

        revealButton.frame = NSRect(x: frameRect.width - 94, y: 4, width: 94, height: 18)
        revealButton.controlSize = .small
        revealButton.font = .systemFont(ofSize: 10)
        revealButton.target = self
        revealButton.action = #selector(toggleReveal)
        addSubview(revealButton)

        observer = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification,
            object: textField,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 等 NSAlert 的窗口真正成为 key window 后再抢焦点。
        DispatchQueue.main.async { [weak self] in self?.focus() }
    }

    func focus() {
        window?.makeFirstResponder(textField)
        refresh()
    }

    @objc private func toggleReveal() {
        refresh()
    }

    private func refresh() {
        let value = textField.stringValue
        let bullets = String(repeating: "●", count: min(value.count, 24))
        if value.isEmpty {
            statusLabel.stringValue = "支持中文密码，可直接输入"
        } else {
            statusLabel.stringValue = bullets + "  \(value.count) 个字符"
        }

        let visible = revealButton.state == .on
        let color: NSColor = visible ? .labelColor : .clear
        textField.textColor = color
        if let editor = textField.currentEditor() as? NSTextView {
            editor.textColor = color
        }
    }
}
