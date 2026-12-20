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
    @Published var runningStatusText: String = "解压中，请稍候…"
    @Published var operationVerb: String = "解压"
    var onCancel: (() -> Void)?
    var onClose: (() -> Void)?
    var onDragChanged: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?
}

struct ArchiveProgressView: View {
    static let panelSize = CGSize(width: 404, height: 158)

    @ObservedObject var model: ArchiveProgressModel
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @GestureState private var isDragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconTint)
                Text(model.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if !percentText.isEmpty {
                    Text(percentText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button {
                    model.onClose?()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(LiquidGlassIconButtonStyle())
                .scaleEffect(0.82)
                .frame(width: 24, height: 24)
                .help(model.running ? "关闭窗口（后台继续\(model.operationVerb)）" : "关闭")
                .accessibilityLabel(model.running ? "关闭进度窗口并在后台继续\(model.operationVerb)" : "关闭")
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
                    Text((model.indeterminate || model.fraction > 0) ? model.runningStatusText : "正在准备…")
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
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .updating($isDragging) { _, state, _ in
                    state = true
                }
                .onChanged { _ in
                    model.onDragChanged?(NSEvent.mouseLocation)
                }
                .onEnded { _ in
                    model.onDragEnded?()
                }
        )
        .onChange(of: isDragging) { active in
            if !active {
                model.onDragEnded?()
            }
        }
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
    var onClose: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}

final class ArchiveProgressPanelController: NSObject, NSWindowDelegate {
    private let model = ArchiveProgressModel()
    private var panel: ArchiveProgressPanel?
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var beganAt = Date()
    private var finished = false
    private var dismissedByUser = false
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var keyMonitor: Any?

    var onCancel: (() -> Void)?

    var isVisible: Bool { panel?.isVisible ?? false }
    var contentView: NSView? { panel?.contentView }

    func begin(title: String,
               indeterminate: Bool = false,
               operationVerb: String = "解压",
               runningStatusText: String? = nil,
               canCancel: Bool = true) {
        beganAt = Date()
        finished = false
        dismissedByUser = false
        dragStartMouse = nil
        dragStartOrigin = nil
        model.title = title
        model.detail = ""
        model.fraction = 0
        model.indeterminate = indeterminate
        model.running = true
        model.success = true
        model.canCancel = canCancel
        model.operationVerb = operationVerb
        model.runningStatusText = runningStatusText ?? "\(operationVerb)中，请稍候…"
        model.onCancel = { [weak self] in
            self?.onCancel?()
        }
        model.onClose = { [weak self] in
            self?.dismissByUser()
        }
        model.onDragChanged = { [weak self] mouse in
            self?.handleDrag(to: mouse)
        }
        model.onDragEnded = { [weak self] in
            self?.endDrag()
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
        if !dismissedByUser, !isVisible, Date().timeIntervalSince(beganAt) > 0.35 {
            show()
        }
    }

    func updateIndeterminate(detail: String? = nil) {
        guard !finished else { return }
        model.indeterminate = true
        if let detail, !detail.isEmpty { model.detail = detail }
        if !dismissedByUser, !isVisible, Date().timeIntervalSince(beganAt) > 0.35 {
            show()
        }
    }

    func finish(success: Bool, message: String, cancelled: Bool = false) {
        finished = true
        showWork?.cancel()
        model.running = false
        model.success = success
        model.fraction = success ? 1 : model.fraction
        let verb = model.operationVerb
        let title: String
        if cancelled {
            title = "已取消\(verb)"
        } else {
            title = success ? "已\(verb)" : "\(verb)失败"
        }
        model.title = model.title.replacingOccurrences(of: "正在\(verb)", with: title)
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

    func applyAppearance(_ mode: InterfaceAppearance) {
        panel?.appearance = mode.nsAppearance
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        showWork?.cancel()
        showWork = nil
        endDrag()
        removeKeyMonitor()
        guard let panel else { return }
        panel.orderOut(nil)
        panel.contentViewController = nil
        self.panel = nil
    }

    private func dismissByUser() {
        dismissedByUser = true
        hide()
    }

    private func handleDrag(to mouse: NSPoint) {
        guard let panel else { return }
        if dragStartMouse == nil || dragStartOrigin == nil {
            dragStartMouse = mouse
            dragStartOrigin = panel.frame.origin
        }
        guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        let origin = NSPoint(
            x: startOrigin.x + (mouse.x - startMouse.x),
            y: startOrigin.y + (mouse.y - startMouse.y)
        )
        panel.setFrameOrigin(origin)
    }

    private func endDrag() {
        dragStartMouse = nil
        dragStartOrigin = nil
    }

    private func show() {
        guard !finished, !dismissedByUser, panel == nil else { return }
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
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = SettingsStore.shared.settings.interfaceAppearance.nsAppearance
        panel.onClose = { [weak self] in self?.dismissByUser() }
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
            guard event.keyCode == 53,
                  let self,
                  let panel = self.panel,
                  event.window === panel else { return event }
            self.dismissByUser()
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit {
        showWork?.cancel()
        hideWork?.cancel()
        removeKeyMonitor()
    }

    func windowWillClose(_ notification: Notification) {
        showWork?.cancel()
        showWork = nil
        hideWork?.cancel()
        hideWork = nil
        endDrag()
        removeKeyMonitor()
        panel = nil
    }
}
