import SwiftUI
import AppKit

final class ArchiveCompressPanelModel: ObservableObject {

    enum SplitPreset: String, CaseIterable, Identifiable {
        case mb10 = "10m"
        case mb50 = "50m"
        case mb100 = "100m"
        case mb500 = "500m"
        case gb1 = "1g"
        case custom = "custom"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .mb10: return "10 MB"
            case .mb50: return "50 MB"
            case .mb100: return "100 MB"
            case .mb500: return "500 MB"
            case .gb1: return "1 GB"
            case .custom: return "自定义"
            }
        }
    }

    enum SizeUnit: String, CaseIterable, Identifiable {
        case mb = "m"
        case gb = "g"

        var id: String { rawValue }
        var title: String { self == .mb ? "MB" : "GB" }
    }

    let sources: [URL]

    @Published var destinationDirectory: URL
    @Published var archiveName: String
    @Published var format: ArchiveCompressionFormat
    @Published var level: ArchiveCompressionLevel
    @Published var enableEncryption: Bool = false
    @Published var password: String = ""
    @Published var confirmPassword: String = ""
    @Published var showPassword: Bool = false
    @Published var encryptHeaders: Bool = true
    @Published var enableSplit: Bool = false
    @Published var splitPreset: SplitPreset = .mb100
    @Published var customSplitValue: String = "200"
    @Published var customSplitUnit: SizeUnit = .mb
    @Published var excludeAppleMetadata: Bool = true
    @Published var errorText: String?

    var onStart: ((ArchiveCompressionRequest) -> Void)?
    var onCancel: (() -> Void)?

    private static let formatDefaultsKey = "clipstats.archive.compressFormat"
    private static let levelDefaultsKey = "clipstats.archive.compressLevel"

    init(sources: [URL]) {
        self.sources = sources
        let defaultDir = sources.first?.deletingLastPathComponent()
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        self.destinationDirectory = defaultDir
        self.archiveName = ArchiveCompressionRequest.defaultArchiveName(for: sources)

        if let savedFormat = UserDefaults.standard.string(forKey: Self.formatDefaultsKey),
           let parsed = ArchiveCompressionFormat(rawValue: savedFormat) {
            self.format = parsed
        } else {
            self.format = .zip
        }
        if UserDefaults.standard.object(forKey: Self.levelDefaultsKey) != nil,
           let parsed = ArchiveCompressionLevel(rawValue: UserDefaults.standard.integer(forKey: Self.levelDefaultsKey)) {
            self.level = parsed
        } else {
            self.level = .normal
        }
    }

    var sourceSummary: String {
        if sources.count == 1, let first = sources.first {
            return "「\(first.lastPathComponent)」"
        }
        let preview = sources.prefix(2).map(\.lastPathComponent).joined(separator: "、")
        if sources.count > 2 {
            return "\(sources.count) 个项目（\(preview) 等）"
        }
        return "\(sources.count) 个项目（\(preview)）"
    }

    var displayDestination: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = destinationDirectory.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~/" + path.dropFirst(home.count + 1)
        }
        return path
    }

    var resolvedSplitSpec: String? {
        guard format.supportsSplitVolume, enableSplit else { return nil }
        if splitPreset != .custom {
            return splitPreset.rawValue
        }
        let trimmed = customSplitValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), value >= 1 else { return nil }
        return "\(value)\(customSplitUnit.rawValue)"
    }

    var previewFileName: String {
        let req = ArchiveCompressionRequest(
            sources: sources,
            destinationDirectory: destinationDirectory,
            archiveName: archiveName,
            format: format,
            level: level,
            password: nil,
            encryptHeaders: encryptHeaders,
            splitVolumeSpec: resolvedSplitSpec,
            excludeAppleMetadata: excludeAppleMetadata
        )
        return req.previewFileName
    }

    func chooseDestination() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = true
        picker.directoryURL = destinationDirectory
        picker.prompt = "选择"
        picker.message = "选择压缩包的保存位置"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        destinationDirectory = url
        errorText = nil
    }

    func submit() {
        errorText = nil

        var finalPassword: String?
        if format.supportsEncryption && enableEncryption {
            if password.isEmpty {
                errorText = "请输入压缩密码"
                return
            }
            if password.contains("\n") || password.contains("\r") {
                errorText = "密码不能包含换行符"
                return
            }
            if !showPassword && password != confirmPassword {
                errorText = "两次输入的密码不一致"
                return
            }
            finalPassword = password
        }

        var splitSpec: String?
        if format.supportsSplitVolume && enableSplit {
            guard let spec = resolvedSplitSpec else {
                errorText = "分卷大小请输入大于等于 1 的整数"
                return
            }
            splitSpec = spec
        }

        UserDefaults.standard.set(format.rawValue, forKey: Self.formatDefaultsKey)
        UserDefaults.standard.set(level.rawValue, forKey: Self.levelDefaultsKey)

        let request = ArchiveCompressionRequest(
            sources: sources,
            destinationDirectory: destinationDirectory,
            archiveName: archiveName,
            format: format,
            level: level,
            password: finalPassword,
            encryptHeaders: format.supportsHeaderEncryption && encryptHeaders,
            splitVolumeSpec: splitSpec,
            excludeAppleMetadata: excludeAppleMetadata
        )
        onStart?(request)
    }
}

struct ArchiveCompressPanelView: View {
    @ObservedObject var model: ArchiveCompressPanelModel
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            destinationRow
            nameRow
            formatSection
            levelSection

            if model.format.supportsEncryption || model.format.supportsSplitVolume {
                divider
                encryptionSection
                splitSection
            } else {
                Text("tar.gz 格式不支持加密与分卷压缩；如需加密或分卷请选择 ZIP 或 7z。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Toggle("排除 .DS_Store 与 macOS 元数据", isOn: $model.excludeAppleMetadata)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))

            divider
            footerRow
        }
        .padding(18)
        .frame(width: 476)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GlassBackdrop(material: .underWindowBackground)
        }
        .preferredColorScheme(store.settings.interfaceAppearance.colorScheme)
    }

    // MARK: - 区块

    private var headerSection: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x0A84FF), Color(hex: 0x0062D2)],
                                         startPoint: .top, endPoint: .bottom))
                LiquidGlassStyle.surfaceGloss(for: colorScheme)
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text("压缩文件")
                    .font(.system(size: 14, weight: .semibold))
                Text("将压缩 " + model.sourceSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    private var destinationRow: some View {
        HStack(spacing: 8) {
            Text("保存位置")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(model.displayDestination)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .liquidGlassControl(cornerRadius: 8, isActive: false)
            Button("更改…") { model.chooseDestination() }
                .buttonStyle(LiquidGlassButtonStyle())
        }
    }

    private var nameRow: some View {
        HStack(spacing: 8) {
            Text("归档名称")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            TextField("归档名称", text: $model.archiveName)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .liquidGlassControl(cornerRadius: 8, isActive: false)
                .onSubmit { model.submit() }
        }
    }

    private var formatSection: some View {
        HStack(spacing: 8) {
            Text("压缩格式")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            HStack(spacing: 7) {
                ForEach(ArchiveCompressionFormat.allCases) { item in
                    optionChip(title: item.title, selected: model.format == item) {
                        model.format = item
                        model.errorText = nil
                    }
                }
            }
        }
    }

    private var levelSection: some View {
        HStack(spacing: 8) {
            Text("压缩级别")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            HStack(spacing: 7) {
                ForEach(ArchiveCompressionLevel.allCases) { item in
                    optionChip(title: item.title, selected: model.level == item) {
                        model.level = item
                    }
                }
            }
        }
    }

    private var encryptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("加密压缩（AES-256）", isOn: $model.enableEncryption)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                if model.enableEncryption {
                    Toggle("显示密码", isOn: $model.showPassword)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if model.enableEncryption {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        if model.showPassword {
                            TextField("输入密码（支持中文密码）", text: $model.password)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .liquidGlassControl(cornerRadius: 8, isActive: false)
                        } else {
                            SecureField("输入密码", text: $model.password)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .liquidGlassControl(cornerRadius: 8, isActive: false)

                            SecureField("确认密码", text: $model.confirmPassword)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .liquidGlassControl(cornerRadius: 8, isActive: false)
                        }
                    }

                    HStack(spacing: 12) {
                        if model.format.supportsHeaderEncryption {
                            Toggle("加密文件名", isOn: $model.encryptHeaders)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        if !model.showPassword {
                            Text("如需中文密码，请勾选「显示密码」")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.leading, 18)
            }
        }
    }

    private var splitSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("分卷压缩", isOn: $model.enableSplit)
                .toggleStyle(.checkbox)
                .font(.system(size: 12, weight: .medium))

            if model.enableSplit {
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 7),
                        GridItem(.flexible(), spacing: 7),
                        GridItem(.flexible(), spacing: 7),
                    ], spacing: 7) {
                        ForEach(ArchiveCompressPanelModel.SplitPreset.allCases) { preset in
                            optionChip(title: preset.title, selected: model.splitPreset == preset) {
                                model.splitPreset = preset
                                model.errorText = nil
                            }
                        }
                    }

                    if model.splitPreset == .custom {
                        HStack(spacing: 8) {
                            Text("每卷大小")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("200", text: $model.customSplitValue)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 84)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .liquidGlassControl(cornerRadius: 8, isActive: false)
                            HStack(spacing: 5) {
                                ForEach(ArchiveCompressPanelModel.SizeUnit.allCases) { unit in
                                    optionChip(title: unit.title, selected: model.customSplitUnit == unit) {
                                        model.customSplitUnit = unit
                                    }
                                    .frame(width: 48)
                                }
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.leading, 18)
            }
        }
    }

    private var footerRow: some View {
        HStack(spacing: 10) {
            if let error = model.errorText {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else {
                Text("将生成 " + model.previewFileName)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("取消") { model.onCancel?() }
                .buttonStyle(LiquidGlassButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("开始压缩") { model.submit() }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(LiquidGlassStyle.divider(for: colorScheme))
            .frame(height: 1)
    }

    private func optionChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.85))
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected
                              ? Color.accentColor.opacity(0.16)
                              : Color(nsColor: .controlBackgroundColor).opacity(0.42))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(selected
                                      ? Color.accentColor.opacity(0.55)
                                      : Color.primary.opacity(0.07),
                                      lineWidth: 0.8)
                )
        }
        .buttonStyle(.plain)
    }
}

final class ArchiveCompressPanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var model: ArchiveCompressPanelModel?

    var onClose: (() -> Void)?
    var isVisible: Bool { panel?.isVisible ?? false }
    var contentView: NSView? { panel?.contentView }

    func show(sources: [URL], onStart: @escaping (ArchiveCompressionRequest) -> Void) {
        hide()

        let model = ArchiveCompressPanelModel(sources: sources)
        model.onCancel = { [weak self] in self?.hide() }
        model.onStart = { [weak self] request in
            self?.hide()
            onStart(request)
        }
        self.model = model

        let hosting = NSHostingController(rootView: ArchiveCompressPanelView(model: model))
        hosting.sizingOptions = .preferredContentSize

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 476, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "压缩文件"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .windowBackgroundColor
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.appearance = SettingsStore.shared.settings.interfaceAppearance.nsAppearance
        panel.contentViewController = hosting
        panel.delegate = self

        panel.layoutIfNeeded()
        panel.center()
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        guard let panel else { return }
        self.panel = nil
        self.model = nil
        panel.orderOut(nil)
        panel.contentViewController = nil
        onClose?()
    }

    func applyAppearance(_ mode: InterfaceAppearance) {
        panel?.appearance = mode.nsAppearance
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }
}
