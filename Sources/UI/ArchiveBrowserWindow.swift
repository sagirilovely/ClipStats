import SwiftUI
import AppKit

final class ArchiveBrowserModel: ObservableObject {
    let info: ArchiveInfo

    @Published var searchText: String = "" {
        didSet { applyFilter() }
    }
    @Published private(set) var filtered: [ArchiveEntry] = []
    @Published var selection = Set<String>()

    var onExtractAll: (() -> Void)?
    var onExtractSelected: (([ArchiveEntry]) -> Void)?
    var onClose: (() -> Void)?

    init(info: ArchiveInfo) {
        self.info = info
        applyFilter()
    }

    func applyFilter() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            filtered = info.entries
        } else {
            filtered = info.entries.filter {
                $0.displayPath.localizedCaseInsensitiveContains(query)
            }
        }
    }

    var selectedEntries: [ArchiveEntry] {
        info.entries.filter { selection.contains($0.id) }
    }

    var selectedSize: Int64 {
        selectedEntries.reduce(0) { $0.saturatingAdd(max(0, $1.size)) }
    }

    func selectAll() {
        selection = Set(filtered.map(\.id))
    }

    func clearSelection() {
        selection.removeAll()
    }

    func requestExtractAll() {
        onExtractAll?()
    }

    func requestExtractSelected() {
        guard !selectedEntries.isEmpty else { return }
        onExtractSelected?(selectedEntries)
    }

    func requestClose() {
        onClose?()
    }
}

struct ArchiveBrowserView: View {
    static let contentSize = CGSize(width: 780, height: 580)

    @ObservedObject var model: ArchiveBrowserModel
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            header
            divider
            searchBar
            list
            divider
            footer
        }
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
        .background {
            GlassBackdrop(material: .underWindowBackground)
        }
        .preferredColorScheme(store.settings.interfaceAppearance.colorScheme)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x0A84FF), Color(hex: 0x0062D2)],
                                         startPoint: .top, endPoint: .bottom))
                LiquidGlassStyle.surfaceGloss(for: colorScheme)
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(model.info.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    badge(model.info.type)
                    if let volumes = model.info.volumeText { badge(volumes) }
                    if model.info.hasAnyEncryption { badge("加密", tint: .orange) }
                    if model.info.legacyEncoding { badge("GB18030", tint: .purple) }
                    Text("\(model.info.fileCount) 个文件")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if model.info.totalSize > 0 {
                        Text("· 解压后 " + Fmt.bytes(Double(model.info.totalSize)))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 8)

            Button("关闭") { model.requestClose() }
                .buttonStyle(LiquidGlassButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func badge(_ text: String, tint: Color = .accentColor) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.12))
            .clipShape(Capsule())
            .foregroundStyle(tint)
    }

    private var divider: some View {
        Rectangle()
            .fill(LiquidGlassStyle.divider(for: colorScheme))
            .frame(height: 1)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(model.searchText.isEmpty ? Color.secondary : Color.accentColor)
                TextField("搜索压缩包内的文件…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .liquidGlassControl(cornerRadius: 10, isActive: false)

            Button("全选") { model.selectAll() }
                .buttonStyle(LiquidGlassButtonStyle())
            Button("取消选择") { model.clearSelection() }
                .buttonStyle(LiquidGlassButtonStyle())
                .disabled(model.selection.isEmpty)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var list: some View {
        Group {
            if model.filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(model.searchText.isEmpty ? "这个压缩包里没有可展示的文件" : "没有匹配的条目")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.filtered, id: \.id, selection: $model.selection) { entry in
                    ArchiveBrowserRow(entry: entry)
                        .tag(entry.id)
                }
                .listStyle(.inset)
                .environment(\.defaultMinListRowHeight, 30)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(selectionText)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                model.requestExtractSelected()
            } label: {
                Text(model.selection.isEmpty ? "解压所选…" : "解压所选（\(model.selectedEntries.count)）…")
            }
            .buttonStyle(LiquidGlassButtonStyle())
            .disabled(model.selection.isEmpty)

            Button {
                model.requestExtractAll()
            } label: {
                Text("解压全部…")
            }
            .buttonStyle(LiquidGlassButtonStyle(prominent: true))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private var selectionText: String {
        if model.selection.isEmpty {
            return "共 \(model.filtered.count) 项"
        }
        var text = "已选 \(model.selectedEntries.count) 项"
        if model.selectedSize > 0 {
            text += " · " + Fmt.bytes(Double(model.selectedSize))
        }
        return text
    }
}

private struct ArchiveBrowserRow: View {
    let entry: ArchiveEntry
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: entry.isDirectory ? "folder.fill" : iconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(entry.isDirectory ? Color(hex: 0xFF9F0A) : iconTint)
                .frame(width: 17)

            Text(entry.displayPath)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.primary)

            if entry.encrypted {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.orange)
                    .help("这个文件已加密")
            }

            Spacer(minLength: 8)

            Text(entry.isDirectory ? "—" : Fmt.bytes(Double(entry.size)))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .trailing)

            Text(shortDate)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 110, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var iconName: String {
        if entry.encrypted { return "doc.fill" }
        return "doc.text.fill"
    }

    private var iconTint: Color {
        Color(hex: 0x64D2FF)
    }

    private var shortDate: String {
        guard !entry.modifiedText.isEmpty else { return "" }
        return String(entry.modifiedText.prefix(16))
    }
}

final class ArchiveBrowserWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: ArchiveBrowserModel?
    private let store = SettingsStore.shared

    var onClose: (() -> Void)?

    func show(info: ArchiveInfo,
              onExtractAll: @escaping () -> Void,
              onExtractSelected: @escaping ([ArchiveEntry]) -> Void) {
        hide()

        let model = ArchiveBrowserModel(info: info)
        model.onExtractAll = onExtractAll
        model.onExtractSelected = onExtractSelected
        model.onClose = { [weak self] in self?.hide() }
        self.model = model

        let hosting = NSHostingController(rootView: ArchiveBrowserView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = "压缩包：" + info.displayName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(ArchiveBrowserView.contentSize)
        window.isReleasedWhenClosed = false
        window.appearance = store.settings.interfaceAppearance.nsAppearance
        window.backgroundColor = .windowBackgroundColor
        window.center()
        window.delegate = self

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func hide() {
        guard let window else { return }
        self.window = nil
        self.model = nil
        window.orderOut(nil)
        onClose?()
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var contentView: NSView? { window?.contentView }

    func applyAppearance(_ mode: InterfaceAppearance) {
        window?.appearance = mode.nsAppearance
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }
}
