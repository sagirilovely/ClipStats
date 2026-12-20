import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject private var updateChecker = UpdateChecker.shared
    @ObservedObject private var finderManager = FinderExtensionManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            topNavBar
            liquidDivider
            contentArea
        }
        .frame(width: 760, height: 620)
        .background { settingsWindowBackdrop }
        .preferredColorScheme(store.settings.interfaceAppearance.colorScheme)
        .onAppear {
            viewModel.refreshCount()
            finderManager.refresh()
        }
        .onDisappear { viewModel.stopRecording() }
    }

    /// 窗口底：macOS 26 起用系统液态玻璃，旧系统退回 vibrancy。
    /// 玻璃上再压一层很淡的窗口底色，保证长文本的对比度（HIG：可读性优先于质感）。
    @ViewBuilder
    private var settingsWindowBackdrop: some View {
        // 同 LiquidGlass：.glassEffect 只在 Swift 6.2+ 的 SDK 里存在
        #if os(macOS) && compiler(>=6.2)
        if #available(macOS 26.0, *),
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            ZStack {
                Color.clear
                    .glassEffect(.regular, in: .rect(cornerRadius: 12))
                Color(nsColor: .windowBackgroundColor)
                    .opacity(colorScheme == .dark ? 0.62 : 0.52)
            }
        } else {
            GlassBackdrop(material: .underWindowBackground)
        }
        #else
        GlassBackdrop(material: .underWindowBackground)
        #endif
    }

    // MARK: - 顶部液态导航栏

    private var topNavBar: some View {
        HStack(spacing: 12) {
            // 应用徽标与标题
            HStack(spacing: 8) {
                // 左上角徽标：用打包进 App 的图标，和关于页 / Finder 保持同一个
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)

                Text("ClipStats")
                    .font(.system(size: 13, weight: .semibold))
            }

            Spacer()

            // 居中/右侧液态玻璃分段选项卡
            HStack(spacing: 3) {
                ForEach(SettingsTab.allCases) { tab in
                    tabButton(tab)
                }
            }
            .padding(3)
            .background(
                Capsule()
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.25 : 0.42))
            )
            .overlay(
                Capsule().strokeBorder(LiquidGlassStyle.cardRimStroke(for: colorScheme), lineWidth: 0.7)
            )

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func tabButton(_ tab: SettingsTab) -> some View {
        let isSelected = viewModel.tab == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                viewModel.tab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.icon)
                    .font(.system(size: 10.5))
                Text(tab.rawValue)
                    .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                ZStack {
                    if isSelected {
                        Capsule()
                            .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.25 : 0.16))
                        Capsule()
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.34))
                        LiquidGlassStyle.surfaceGloss(for: colorScheme)
                    }
                }
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.48) : Color.clear,
                        lineWidth: 0.8
                    )
            )
            // 未选中时背景透明，补一个与视觉一致的命中区域
            .contentShape(Capsule())
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    private var liquidDivider: some View {
        Rectangle()
            .fill(LiquidGlassStyle.divider(for: colorScheme))
            .frame(height: 1)
    }

    // MARK: - 主内容区

    @ViewBuilder
    private var contentArea: some View {
        switch viewModel.tab {
        case .statusBar: statusBarTab
        case .appearance: appearanceTab
        case .sampling: samplingTab
        case .clipboard: clipboardTab
        case .hotkey: hotkeyTab
        case .integration: integrationTab
        case .about: aboutTab
        }
    }

    // MARK: - 状态栏页签

    private var statusBarTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 实时预览卡片
                GlassCard(title: "状态栏实时预览", icon: "sparkles", tint: .blue) {
                    VStack(alignment: .leading, spacing: 10) {
                        previewBar
                        Text("预览反映当前选中的模块、标签模式及排序；关闭开关即可在状态栏中隐藏。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                // 模块排序与开关
                GlassCard(title: "监控模块与排序", icon: "list.bullet.indent", tint: .indigo) {
                    VStack(spacing: 6) {
                        ForEach(Array(store.settings.segments.enumerated()), id: \.element.kind) { index, segment in
                            segmentRow(index: index, segment: segment)
                            if index < store.settings.segments.count - 1 {
                                Divider().opacity(0.3)
                            }
                        }
                    }
                }

                // 显示偏好
                GlassCard(title: "显示配置", icon: "slider.horizontal.3", tint: .teal) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 24) {
                            Toggle("CPU 数值附带温度", isOn: binding(\.showCPUWithTemperature))
                            Toggle("开机自动启动", isOn: binding(\.launchAtLogin))
                        }
                        .font(.system(size: 12))

                        HStack(spacing: 24) {
                            Toggle("音乐模块仅在播放时显示", isOn: binding(\.musicSegmentOnlyWhilePlaying))
                            Spacer()
                        }
                        .font(.system(size: 12))

                        Divider().opacity(0.3)

                        HStack(spacing: 12) {
                            Text("温度取值")
                                .font(.system(size: 12))
                                .frame(width: 80, alignment: .leading)
                            Picker("", selection: binding(\.temperatureMode)) {
                                ForEach(TemperatureMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 170)

                            Text("平均值更平滑，最高值反映最热核心")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }

                        HStack(spacing: 12) {
                            Text("字号大小")
                                .font(.system(size: 12))
                                .frame(width: 80, alignment: .leading)
                            Slider(value: binding(\.barFontSize), in: 10...16, step: 1)
                                .frame(width: 170)
                            Text("\(Int(store.settings.barFontSize)) pt")
                                .font(.system(size: 11, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                            Spacer()
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func segmentRow(index: Int, segment: SegmentConfig) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: binding(\.segments[index].enabled))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(segment.enabled ? Color.blue.opacity(0.15) : Color.primary.opacity(0.05))
                    .frame(width: 26, height: 26)
                Image(systemName: segment.kind.symbolName)
                    .font(.system(size: 12))
                    .foregroundStyle(segment.enabled ? Color.blue : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(segment.kind.title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(segment.kind.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("", selection: binding(\.segments[index].labelMode)) {
                // 音乐模块没有数值可显示，选「无」会退化成 0 宽命中区，因此不提供
                ForEach(SegmentLabelMode.allCases.filter {
                    segment.kind != .music || $0 != .none
                }) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 82)

            // 音乐模块只有图标，没有数值可显示
            if segment.kind != .music {
                Toggle("数值", isOn: binding(\.segments[index].showText))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            } else {
                Text("无数值")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 44)
            }

            HStack(spacing: 4) {
                Button { move(index, by: -1) } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9, weight: .bold))
                        .padding(5)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(index == 0)

                Button { move(index, by: 1) } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .padding(5)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(index >= store.settings.segments.count - 1)
            }
        }
        .padding(.vertical, 3)
    }

    private var previewBar: some View {
        HStack(spacing: 12) {
            Text("菜单栏效果")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(spacing: CGFloat(max(5, store.settings.appearance.segmentSpacing))) {
                ForEach(store.settings.segments.filter { $0.enabled }) { segment in
                    HStack(spacing: 2.5) {
                        switch segment.labelMode {
                        case .symbol:
                            Image(systemName: segment.kind.symbolName).font(.system(size: 10))
                        case .text:
                            Text(segment.kind.textLabel).font(.system(size: 10.5))
                        case .none:
                            // 音乐模块的实际状态栏会回落到音符图标，这里保持一致
                            if segment.kind == .music {
                                Image(systemName: segment.kind.symbolName).font(.system(size: 10))
                            }
                        }
                        if segment.showText && segment.kind != .music {
                            Text(sampleText(segment.kind))
                                .font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(0.2))
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                }
            )

            Spacer()
        }
    }

    private func sampleText(_ kind: SegmentKind) -> String {
        switch kind {
        case .cpu: return "23% 62°"
        case .gpu: return "48%"
        case .memory: return "68%"
        case .thermal: return "62°"
        case .network: return store.settings.networkVertical ? "↑86K\n↓1.2M" : "↓1.2M ↑86K"
        case .clipboard: return "36"
        case .music: return ""
        }
    }

    // MARK: - 外观页签

    private var appearanceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(title: "界面主题", icon: "circle.lefthalf.filled", tint: .indigo) {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 10) {
                            ForEach(InterfaceAppearance.allCases) { mode in
                                interfaceThemeButton(mode)
                            }
                            Spacer()
                        }
                        Text("夜览模式使用深色玻璃材质；进程面板右上角的主题按钮可快速切换。状态栏自定义颜色保持不变。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }

                GlassCard(title: "尺寸与布局", icon: "ruler.fill", tint: .purple) {
                    VStack(alignment: .leading, spacing: 12) {
                        sliderRow("字号大小", value: binding(\.barFontSize), range: 10...16, step: 1, suffix: "pt")
                        sliderRow("图标大小", value: binding(\.appearance.iconPointSize), range: 8...18, step: 1, suffix: "pt")
                        sliderRow("模块间距", value: binding(\.appearance.segmentSpacing), range: 5...20, step: 1, suffix: "pt")
                        Text("模块间距就是 CSS 的 gap：相邻模块真实文字之间的距离，每个模块后面都留同样宽。最小 5pt，再小会粘字。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                        sliderRow("左右内边距", value: binding(\.appearance.horizontalPadding), range: 0...20, step: 1, suffix: "pt")
                        if store.settings.appearance.backgroundStyle != .none {
                            Text("开背景时左右会按圆角大小自动留出 6–8pt，避免胶囊弧线压到首尾文字。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }

                        Divider().opacity(0.3)

                        Text("数值在固定槽位内统一右对齐（箭头之类的固定前缀贴左），这样模块右缘永远对齐、间距严格等距。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)

                        HStack(spacing: 12) {
                            Text("网速布局")
                                .font(.system(size: 12))
                                .frame(width: 80, alignment: .leading)
                            Picker("", selection: binding(\.networkVertical)) {
                                Text("左右").tag(false)
                                Text("上下").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 170)
                            Text("上下排列（上传在上、下载在下）更省横向空间")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Toggle("稳定状态栏总宽度（数值变化不挤动菜单栏）", isOn: binding(\.stabilizeBarWidth))
                                .font(.system(size: 12))
                            Text("数值变小时不会立刻收窄：持续变小几秒后才收缩，跳动的数字不会牵着菜单栏一起抖。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                GlassCard(title: "状态栏背景", icon: "paintpalette.fill", tint: .pink) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Text("背景样式")
                                .font(.system(size: 12))
                                .frame(width: 80, alignment: .leading)
                            Picker("", selection: binding(\.appearance.backgroundStyle)) {
                                ForEach(BarBackgroundStyle.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                            Spacer()
                        }

                        if store.settings.appearance.backgroundStyle != .none {
                            if store.settings.appearance.backgroundStyle == .solid {
                                ColorPicker("背景颜色", selection: colorBinding(\.appearance.backgroundColor), supportsOpacity: false)
                                    .font(.system(size: 12))
                            }
                            sliderRow("不透明度", value: binding(\.appearance.backgroundOpacity),
                                      range: 0.05...1, step: 0.05, suffix: "", format: "%.2f")
                            sliderRow("背景圆角", value: binding(\.appearance.cornerRadius), range: 0...14, step: 1, suffix: "pt")

                            if store.settings.appearance.backgroundStyle == .glass {
                                Text("液态玻璃由系统材质绘制（折射与边缘高光），颜色不参与；不透明度控制玻璃浓度。开启后左右会自动留出与圆角匹配的呼吸空间。")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                GlassCard(title: "文字色彩", icon: "character.textbox", tint: .cyan) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("自定义字体颜色", isOn: binding(\.appearance.useCustomTextColor))
                            .font(.system(size: 12))

                        if store.settings.appearance.useCustomTextColor {
                            ColorPicker("字体颜色", selection: colorBinding(\.appearance.textColor), supportsOpacity: false)
                                .font(.system(size: 12))
                        } else {
                            Text("关闭时自适应系统菜单栏（深浅色模式自动适配）。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func interfaceThemeButton(_ mode: InterfaceAppearance) -> some View {
        let isSelected = store.settings.interfaceAppearance == mode
        return Button {
            store.set { $0.interfaceAppearance = mode }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: mode.icon)
                    .font(.system(size: 12, weight: .medium))
                Text(mode.rawValue)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .frame(width: 112, height: 32)
            .liquidGlassControl(cornerRadius: 10, isActive: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                           step: Double, suffix: String, format: String? = nil) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12))
                .frame(width: 80, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .frame(width: 220)
            Text(String(format: format ?? "%.0f", value.wrappedValue) + suffix)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
                .frame(width: 60, alignment: .leading)
            Spacer()
        }
    }

    private func colorBinding(_ keyPath: WritableKeyPath<AppSettings, String>) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: ColorHex.nsColor(store.settings[keyPath: keyPath])) },
            set: { newValue in
                let color = NSColor(newValue).usingColorSpace(.sRGB) ?? .white
                store.set { $0[keyPath: keyPath] = ColorHex.hex(color) }
            }
        )
    }

    // MARK: - 刷新频率页签

    private var samplingTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(title: "采集刷新频率", icon: "gauge.with.needle.fill", tint: .orange) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("采样间隔越短越平滑灵敏，CPU 占用也相应稍高。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        intervalRow(title: "系统核心指标", detail: "CPU / GPU / 内存 / 网速",
                                    value: binding(\.metricsInterval), range: 0.5...10, step: 0.5)
                        Divider().opacity(0.3)
                        intervalRow(title: "温度传感器", detail: "通过 SMC 私有接口读取",
                                    value: binding(\.thermalInterval), range: 1...30, step: 1)
                        Divider().opacity(0.3)
                        intervalRow(title: "剪贴板轮询", detail: "监测剪贴板复制事件的延迟",
                                    value: binding(\.clipboardPollInterval), range: 0.2...2, step: 0.1)
                    }
                }

                Button {
                    store.resetToDefaults()
                } label: {
                    Text("恢复默认频率设置")
                        .font(.system(size: 12))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(18)
        }
    }

    private func intervalRow(title: String, detail: String, value: Binding<Double>,
                             range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Spacer()
                Text(String(format: "%.1f 秒", value.wrappedValue))
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(Color.blue)
            }
            Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Slider(value: value, in: range, step: step)
                .frame(maxWidth: 380)
        }
    }

    // MARK: - 剪贴板页签

    private var clipboardTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(title: "记录规则与安全", icon: "lock.shield.fill", tint: .green) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("记录剪贴板历史", isOn: binding(\.clipboardEnabled))
                            .font(.system(size: 13, weight: .medium))

                        Toggle("跳过密码管理器和敏感临时内容", isOn: binding(\.skipSensitive))
                            .font(.system(size: 12.5))
                        Text("自动识别 org.nspasteboard.ConcealedType 标记，1Password、Bitwarden 等密码管理器复制的内容不会记录入库。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Divider().opacity(0.4)

                        Toggle("悬停预览时读取文本文件内容", isOn: binding(\.previewFileContents))
                            .font(.system(size: 12.5))
                        Text("悬停剪贴板里的文件条目时，读取文本文件的前几行做预览。读取桌面、文稿、下载等受系统保护的目录时，macOS 会弹一次文件访问授权；关闭此项后只显示文件名与大小。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                GlassCard(title: "存储配额", icon: "internaldrive.fill", tint: .blue) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Text("历史保留上限").font(.system(size: 12.5)).frame(width: 90, alignment: .leading)
                            Stepper(value: binding(\.clipboardMaxItems), in: 20...5000, step: 20) {
                                Text("\(store.settings.clipboardMaxItems) 条")
                                    .font(.system(size: 12, design: .monospaced))
                            }
                            .frame(width: 180)
                            Spacer()
                        }

                        HStack(spacing: 12) {
                            Text("单张图片上限").font(.system(size: 12.5)).frame(width: 90, alignment: .leading)
                            Stepper(value: imageSizeBinding, in: 1...50, step: 1) {
                                Text("\(store.settings.maxImageBytes / (1024 * 1024)) MB")
                                    .font(.system(size: 12, design: .monospaced))
                            }
                            .frame(width: 180)
                            Spacer()
                        }
                    }
                }

                GlassCard(title: "历史数据管理", icon: "trash.fill", tint: .red) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Text("数据库当前包含")
                                .font(.system(size: 12))
                            Text("\(viewModel.clipboardCount) 条记录")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())

                            Button("刷新") { viewModel.refreshCount() }
                                .font(.system(size: 11))
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                        }

                        Button {
                            ClipboardStore.shared.clear()
                            viewModel.refreshCount()
                            NotificationCenter.default.post(name: .clipboardHistoryCleared, object: nil)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "trash")
                                Text("清空全部剪贴板历史")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.red.opacity(0.25), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(18)
        }
    }

    private var imageSizeBinding: Binding<Int> {
        Binding(
            get: { store.settings.maxImageBytes / (1024 * 1024) },
            set: { newValue in
                store.set { settings in
                    settings.maxImageBytes = newValue * 1024 * 1024
                }
            }
        )
    }

    // MARK: - 快捷键页签

    private var hotkeyTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(title: "全局快捷键", icon: "command", tint: .blue) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("基于 Carbon 全局事件注册，无需辅助功能（Accessibility）权限。每个快捷键要求至少包含一个修饰键（⌘ / ⌥ / ⌃ / ⇧）。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        if let conflict = viewModel.hotKeyConflictMessage {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(conflict)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.orange)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }

                        hotKeyRow(
                            slot: .clipboardPanel,
                            subtitle: "随时随地呼出剪贴板历史面板",
                            defaultConfig: .optionCommandV
                        )

                        Divider().opacity(0.25)

                        hotKeyRow(
                            slot: .screenshot,
                            subtitle: "冻结全屏进行区域框选、标注、取色或钉住悬浮",
                            defaultConfig: .optionA
                        )

                        Divider().opacity(0.25)

                        hotKeyRow(
                            slot: .pinClipboard,
                            subtitle: "将当前系统剪贴板中的图片直接钉到屏幕最顶层",
                            defaultConfig: .optionCommandP
                        )
                    }
                }
            }
            .padding(18)
        }
    }

    private func hotKeyRow(slot: HotKeySlot, subtitle: String, defaultConfig: HotKeyConfig) -> some View {
        let current = viewModel.hotKey(for: slot, in: store.settings)
        let isRecording = viewModel.recordingSlot == slot

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(current?.display ?? "未设置")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4.5)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8)
                    )
            }

            HStack(spacing: 8) {
                Button {
                    if isRecording {
                        viewModel.stopRecording()
                    } else {
                        viewModel.startRecording(slot: slot, store: store)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isRecording {
                            Circle().fill(Color.red).frame(width: 7, height: 7)
                        }
                        Text(isRecording ? "请按下组合键…（Esc 取消）" : "录制快捷键")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(isRecording ? Color.red.opacity(0.12) : Color.blue.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isRecording ? Color.red.opacity(0.4) : Color.blue.opacity(0.3), lineWidth: 0.8)
                    )
                    .foregroundStyle(isRecording ? Color.red : Color.blue)
                }
                .buttonStyle(.plain)

                Button("恢复默认 (\(defaultConfig.display))") {
                    viewModel.setHotKey(defaultConfig, for: slot, in: store)
                }
                .font(.system(size: 11.5))
                .disabled(current == defaultConfig)

                Button("清除") {
                    viewModel.setHotKey(nil, for: slot, in: store)
                }
                .font(.system(size: 11.5))
                .disabled(current == nil)
            }
        }
    }

    // MARK: - 集成页签

    private static func integrationStatusColor(_ status: FinderExtensionManager.Status) -> Color {
        switch status {
        case .enabled: return .green
        case .unregistered: return .orange
        case .disabled, .unknown: return Color.secondary.opacity(0.4)
        }
    }

    private static let integrationTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var integrationTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(title: "访达右键扩展", icon: "puzzlepiece.extension.fill", tint: .blue) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Self.integrationStatusColor(finderManager.status))
                                .frame(width: 8, height: 8)
                            Text(finderManager.statusText)
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            if let checked = finderManager.lastChecked {
                                Text("上次检测 " + Self.integrationTimeFormatter.string(from: checked))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text("启用后，在访达右键菜单里会出现「ClipStats」：在终端或编辑器中打开、查看图片、压缩/解压与新建文件。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Button {
                                finderManager.openSystemSettings()
                            } label: {
                                Text("打开系统设置…").font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(LiquidGlassButtonStyle())

                            Button("重新检测") { finderManager.refreshWithPolling() }
                                .disabled(finderManager.isWorking)

                            Button("启用扩展") {
                                finderManager.enableWithPluginkit()
                                FinderHUDController.shared.showInfo("正在启用访达扩展…")
                            }
                            .disabled(finderManager.status == .enabled || finderManager.isWorking)

                            Button("重新加载访达") { finderManager.reloadFinder() }
                                .disabled(finderManager.isWorking)
                        }
                    }
                }

                GlassCard(title: "高性能图片查看器", icon: "photo.on.rectangle.angled", tint: .purple) {
                    VStack(alignment: .leading, spacing: 11) {
                        Text("采用两阶段解码与 CATiledLayer 分块瓦片渲染，流畅打开 40MB+ 超高清大图，支持无损缩放、动图/SVG/RAW 查看与矢量标注。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Toggle("单窗口模式（打开新图片时复用现有看图窗口）", isOn: binding(\.imageViewerSingleWindow))
                            .font(.system(size: 12.5))

                        Text("关闭时默认每次打开独立新窗口，方便多图并排对比；有看图窗口打开时会临时显示 Dock 图标支持 ⌘Tab 切换。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        Divider().opacity(0.25)

                        Toggle("纯鼠标滚轮直接缩放图片（以光标位置为中心）", isOn: binding(\.imageViewerScrollWheelZoom))
                            .font(.system(size: 12.5))

                        Text(store.settings.imageViewerScrollWheelZoom
                             ? "已开启：滚轮 / 触控板双指上下滑动直接缩放，⌘ + 滚轮上下滚动，⇧ + 滚轮左右滚动（触控板双指捏合始终可用）。"
                             : "已关闭：直接滚轮平移浏览图片，⌘ + 滚轮以光标位置为中心缩放（触控板双指捏合始终可用）。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Button {
                                ImageViewerCoordinator.shared.setAsDefaultImageViewer { ok, total in
                                    if ok > 0 {
                                        FinderHUDController.shared.showSuccess("已设为 \(ok)/\(total) 种常见图片格式的默认查看器")
                                    } else {
                                        FinderHUDController.shared.showFailure("未能设为默认看图应用，请在访达「显示简介 → 打开方式」中手动设置")
                                    }
                                }
                            } label: {
                                Text("设为常见格式默认看图应用").font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(LiquidGlassButtonStyle())
                        }
                    }
                }

                GlassCard(title: "区域截图与悬浮贴图", icon: "camera.viewfinder", tint: .teal) {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 8) {
                            let granted = viewModel.screenRecordingGranted
                            Circle()
                                .fill(granted ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Text(granted ? "已授予录屏与系统录音权限" : "尚未授予录屏权限（首次截图前需在系统设置中勾选 ClipStats）")
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            Button("重新检测") {
                                viewModel.refreshScreenRecordingPermission()
                            }
                            .font(.system(size: 11))
                        }
                        .onAppear { viewModel.refreshScreenRecordingPermission() }
                        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                            viewModel.refreshScreenRecordingPermission()
                        }

                        Text("基于 ScreenCaptureKit 多屏原生抓帧，支持自由框选、智能窗口吸附、放大镜取色（按 C 复制 HEX）、画笔/框框/箭头/马赛克/序号就地标注，以及可缩放调透明度的悬浮贴图。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Toggle("自动识别并高亮鼠标下的窗口（单击直接选窗口）", isOn: binding(\.screenshotDetectWindows))
                            .font(.system(size: 12.5))

                        Toggle("框选时显示像素放大镜与取色器（按 C 复制色值）", isOn: binding(\.screenshotShowMagnifier))
                            .font(.system(size: 12.5))

                        Toggle("悬浮贴图默认跟随所有桌面空间（Spaces）", isOn: binding(\.screenshotPinFollowSpaces))
                            .font(.system(size: 12.5))

                        HStack(spacing: 8) {
                            Text("默认保存目录")
                                .font(.system(size: 12))
                            Text((store.settings.resolvedScreenshotSaveDirectory.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("选择…") {
                                chooseScreenshotSaveDirectory()
                            }
                            .font(.system(size: 11.5))
                            if !store.settings.screenshotSaveDirectory.isEmpty {
                                Button("恢复默认") {
                                    store.set { $0.screenshotSaveDirectory = "" }
                                }
                                .font(.system(size: 11.5))
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    ScreenshotCoordinator.shared.startRegionCapture()
                                }
                            } label: {
                                Text("立即区域截图").font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(LiquidGlassButtonStyle())

                            Button("打开录屏权限设置…") {
                                ScreenCaptureEngine.openScreenRecordingSettings()
                            }
                            .font(.system(size: 11.5))
                        }
                    }
                }

                GlassCard(title: "文件夹权限", icon: "lock.shield.fill", tint: .orange) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("在桌面、文稿、下载目录新建文件需要授权。可以现在授权，避免第一次右键时被系统拦住。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Button("授权桌面 / 文稿 / 下载") {
                                finderManager.requestProtectedFolderAccess()
                            }
                            Button("检查状态") { finderManager.refreshWithPolling() }
                        }
                    }
                }

                if finderManager.isSequoia {
                    GlassCard(title: "macOS 15 特别说明", icon: "exclamationmark.triangle.fill", tint: .yellow) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("macOS 15 移除了访达扩展的图形开关，macOS 26 起已恢复。可以点上面的「启用扩展」自动完成；失败时复制下面的命令到终端执行。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)

                            Text(finderManager.pluginkitCommand)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.5)))

                            Button("拷贝命令") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(finderManager.pluginkitCommand, forType: .string)
                                FinderHUDController.shared.showSuccess("命令已拷贝")
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private var aboutTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(title: "ClipStats", icon: "info.circle.fill", tint: .indigo) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            // 直接用打包进 App 的图标，和 Dock / Finder 里看到的一致
                            Image(nsImage: NSApp.applicationIconImage)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 52, height: 52)
                                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("ClipStats")
                                    .font(.system(size: 18, weight: .bold))
                                HStack(spacing: 6) {
                                    Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    Text("arm64 原生")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.green.opacity(0.12))
                                        .clipShape(Capsule())
                                        .foregroundStyle(Color.green)
                                }
                            }
                        }

                        Divider().opacity(0.3)

                        Text("优雅精巧的 macOS 菜单栏系统指标监控与剪贴板历史管理器。")
                            .font(.system(size: 12.5))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("底层数据源架构：")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)

                            Text("• host_statistics / host_processor_info：CPU 核心与物理内存")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("• IOAccelerator：GPU 图形处理器占用")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("• sysctl NET_RT_IFLIST2：实时网络上行与下行吞吐")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("• AppleSMC：芯片硅片热敏传感器温度矩阵")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                GlassCard(title: "软件更新", icon: "arrow.down.circle.fill", tint: .blue) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("自动检查更新（每 24 小时一次）", isOn: binding(\.autoCheckUpdates))
                            .font(.system(size: 12.5))
                        Text("这是本应用唯一的网络请求：只向 GitHub 查询最新版本号，不上传剪贴板内容、设备标识或任何使用数据。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            Button {
                                NotificationCenter.default.post(name: .requestUpdateCheck, object: nil)
                            } label: {
                                Text("检查更新")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(LiquidGlassButtonStyle())

                            if let last = updateChecker.lastCheckDate {
                                Text("上次检查：" + Fmt.relativeTime(last))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer()

                            Text("当前 v" + updateChecker.currentVersion)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        if let skipped = updateChecker.skippedVersion {
                            HStack(spacing: 8) {
                                Text("已跳过版本 v" + skipped)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                                Button("恢复提醒") {
                                    updateChecker.resetSkippedVersion()
                                }
                                .buttonStyle(LiquidGlassButtonStyle())
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    // MARK: - 工具方法

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { store.settings[keyPath: keyPath] },
            set: { newValue in store.set { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard store.settings.segments.indices.contains(index),
              store.settings.segments.indices.contains(target) else { return }
        store.set { settings in
            settings.segments.swapAt(index, target)
        }
    }
    private func chooseScreenshotSaveDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择截图默认保存目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = store.settings.resolvedScreenshotSaveDirectory
        if panel.runModal() == .OK, let url = panel.url {
            store.set { $0.screenshotSaveDirectory = url.path }
        }
    }
}

// MARK: - 液态玻璃卡片容器

private struct GlassCard<Content: View>: View {
    let title: String
    let icon: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(0.15))
                        .frame(width: 22, height: 22)
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()
            }

            content()
        }
        .padding(15)
        .liquidGlassCard(cornerRadius: 14)
    }
}

extension Notification.Name {
    static let clipboardHistoryCleared = Notification.Name("clipstats.clipboardHistoryCleared")
    /// 关于页点「检查更新」时发出，由 AppDelegate 统一处理（它持有更新面板）
    static let requestUpdateCheck = Notification.Name("clipstats.requestUpdateCheck")
}
