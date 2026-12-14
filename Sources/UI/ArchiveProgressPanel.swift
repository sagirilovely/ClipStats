import SwiftUI
import AppKit

final class ArchiveProgressModel: ObservableObject {
    @Published var title: String = "正在解压"
    @Published var detail: String = ""
    @Published var fraction: Double = 0
    @Published var indeterminate: Bool = false
    @Published var running: Bool = true
    @Published var success: Bool = true
    @Published var canCancel: Bool = true
    var onCancel: (() -> Void)?
    var onClose: (() -> Void)?
}

struct ArchiveProgressView: View {
    static let panelSize = CGSize(width: 404, height: 158)

    @ObservedObject var model: ArchiveProgressModel
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconTint)
                Text(model.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(percentText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            progressBar

            Text(model.detail.isEmpty ? " " : model.detail)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                if model.running {
                    Text(model.fraction > 0 ? "解压中，请稍候…" : "正在准备…")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                } else {
                    Text(model.success ? "已完成" : "已停止")
                        .font(.system(size: 10))
                        .foregroundStyle(model.success ? Color.green : Color.orange)
                }
                Spacer()
                if model.running {
                    Button("取消") {
                        model.canCancel = false
                        model.detail = "正在取消…"
                        model.onCancel?()
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                    .disabled(!model.canCancel)
                } else {
                    Button("完成") {
                        model.onClose?()
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                }
            }
        }
        .padding(16)
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .liquidGlassPanel(cornerRadius: 18)
        .preferredColorScheme(store.settings.interfaceAppearance.colorScheme)
    }

    private var iconName: String {
        if model.running { return "archivebox.fill" }
        return model.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var iconTint: Color {
        if model.running { return Color.accentColor }
        return model.success ? .green : .orange
    }

    @ViewBuilder
    private var progressBar: some View {
        if model.indeterminate {
            ProgressView()
                .progressViewStyle(.linear)
                .frame(width: 372)
        } else {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(LinearGradient(colors: [Color(hex: 0x0A84FF), Color(hex: 0x64D2FF)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, geometry.size.width * min(max(model.fraction, 0), 1)))
                }
            }
            .frame(width: 372, height: 7)
        }
    }

    private var percentText: String {
        guard model.running, !model.indeterminate else { return "" }
        return "\(Int((min(max(model.fraction, 0), 1)) * 100))%"
    }
}

final class ArchiveProgressPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

final class ArchiveProgressPanelController: NSObject, NSWindowDelegate {
    private let model = ArchiveProgressModel()
    private var panel: ArchiveProgressPanel?
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var beganAt = Date()
    private var finished = false
    private var keyMonitor: Any?

    var onCancel: (() -> Void)?

    var isVisible: Bool { panel?.isVisible ?? false }
    var contentView: NSView? { panel?.contentView }

    func begin(title: String) {
        beganAt = Date()
        finished = false
        model.title = title
        model.detail = ""
        model.fraction = 0
        model.indeterminate = false
        model.running = true
        model.success = true
        model.canCancel = true
        model.onCancel = { [weak self] in
            self?.onCancel?()
        }
        model.onClose = { [weak self] in
            self?.hide()
        }

        showWork?.cancel()
        hideWork?.cancel()
        if ProcessInfo.processInfo.environment["CLIPSTATS_ARCHIVE_PROGRESS_IMMEDIATE"] == "1" {
            show()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.show() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func update(fraction: Double, detail: String? = nil) {
        guard !finished else { return }
        model.fraction = fraction
        model.indeterminate = false
        if let detail, !detail.isEmpty { model.detail = detail }
        if !isVisible, Date().timeIntervalSince(beganAt) > 0.35 {
            show()
        }
    }

    func updateIndeterminate(detail: String? = nil) {
        guard !finished else { return }
        model.indeterminate = true
        if let detail, !detail.isEmpty { model.detail = detail }
        if !isVisible, Date().timeIntervalSince(beganAt) > 0.35 { show() }
    }

    func finish(success: Bool, message: String, cancelled: Bool = false) {
        finished = true
        showWork?.cancel()
        model.running = false
        model.success = success
        model.fraction = success ? 1 : model.fraction
        let title: String
        if cancelled {
            title = "已取消解压"
        } else {
            title = success ? "已解压" : "解压失败"
        }
        model.title = model.title.replacingOccurrences(of: "正在解压", with: title)
        model.indeterminate = false
        model.detail = message
        if isVisible {
            hideWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
        } else {
            hide()
        }
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        showWork?.cancel()
        showWork = nil
        removeKeyMonitor()
        guard let panel else { return }
        panel.orderOut(nil)
        panel.contentViewController = nil
        self.panel = nil
    }

    private func show() {
        guard !finished, panel == nil else { return }
        let panel = ArchiveProgressPanel(
            contentRect: NSRect(origin: .zero, size: ArchiveProgressView.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = SettingsStore.shared.settings.interfaceAppearance.nsAppearance
        panel.onCancel = { [weak self] in self?.onCancel?() }
        panel.delegate = self

        let hosting = NSHostingController(rootView: ArchiveProgressView(model: model))
        hosting.view.frame = NSRect(origin: .zero, size: ArchiveProgressView.panelSize)
        panel.contentViewController = hosting
        panel.setContentSize(ArchiveProgressView.panelSize)

        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - ArchiveProgressView.panelSize.width / 2,
                                         y: screen.minY + 96))
        } else {
            panel.center()
        }
        panel.orderFrontRegardless()
        self.panel = panel
        installKeyMonitor()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            if self.model.running {
                self.onCancel?()
            } else {
                self.hide()
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
    }
}
