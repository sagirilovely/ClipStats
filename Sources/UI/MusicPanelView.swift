import SwiftUI
import AppKit

struct MusicPanelView: View {
    static let panelWidth: CGFloat = 390

    @ObservedObject var model: MusicPanelModel
    @ObservedObject var store: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            liquidDivider
            searchField
            modeRow
            summaryRow
            content
            liquidDivider
            transport
        }
        .frame(width: Self.panelWidth, height: model.panelHeight)
        .liquidGlassPanel(cornerRadius: 20)
        .preferredColorScheme(store.settings.interfaceAppearance.colorScheme)
        .onChange(of: model.defocusToken) { _ in
            searchFocused = false
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "music.note")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            Text("音乐")
                .font(.system(size: 13, weight: .medium))

            if model.isScanning {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.55)
                    .frame(width: 14, height: 14)
            }

            Spacer(minLength: 6)

            folderMenu
            closeButton
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 8)
    }

    private var folderMenu: some View {
        Menu {
            Button {
                model.addFolders()
            } label: {
                Label("添加文件夹…", systemImage: "folder.badge.plus")
            }

            Button {
                model.rescan()
            } label: {
                Label("重新扫描", systemImage: "arrow.clockwise")
            }
            .disabled(model.roots.isEmpty || model.isScanning)

            Button {
                model.reloadLyrics()
            } label: {
                Label("重新读取歌词", systemImage: "text.quote")
            }
            .disabled(model.currentTrack == nil)

            if !model.roots.isEmpty {
                Divider()
                ForEach(model.roots, id: \.self) { path in
                    Button(role: .destructive) {
                        model.removeFolder(path)
                    } label: {
                        Label("移除 \(URL(fileURLWithPath: path).lastPathComponent)", systemImage: "trash")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("音乐库操作")
        .accessibilityLabel("音乐库操作")
    }

    private var closeButton: some View {
        Button {
            model.close()
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(LiquidGlassIconButtonStyle())
        .help("关闭")
        .accessibilityLabel("关闭音乐面板")
    }

    private var liquidDivider: some View {
        Rectangle()
            .fill(LiquidGlassStyle.divider(for: colorScheme))
            .frame(height: 1)
    }

    // MARK: - 搜索与浏览模式

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(model.searchText.isEmpty ? Color.secondary : Color.accentColor)

            TextField("搜索曲目…", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)

            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .liquidGlassControl(
            cornerRadius: LiquidGlassMetrics.concentric(inset: 11),
            isActive: searchFocused
        )
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private var modeRow: some View {
        HStack {
            HStack(spacing: 2) {
                ForEach(MusicPanelModel.BrowseMode.allCases) { mode in
                    modePill(mode)
                }
            }
            .padding(3)
            .background(
                Capsule()
                    .fill(Color(nsColor: .controlBackgroundColor)
                        .opacity(colorScheme == .dark ? 0.22 : 0.38))
            )
            .overlay(
                Capsule().strokeBorder(LiquidGlassStyle.cardRimStroke(for: colorScheme), lineWidth: 0.65)
            )

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func modePill(_ mode: MusicPanelModel.BrowseMode) -> some View {
        let isSelected = model.mode == mode && !model.isSearching
        return Button {
            model.selectMode(mode)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode.icon)
                    .font(.system(size: 9.5))
                Text(mode.rawValue)
                    .font(.system(size: 11, weight: isSelected ? .medium : .regular))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                ZStack {
                    if isSelected {
                        Capsule()
                            .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.15))
                        Capsule()
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.32))
                        LiquidGlassStyle.surfaceGloss(for: colorScheme)
                    }
                }
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.45) : Color.clear,
                        lineWidth: 0.8
                    )
            )
            .contentShape(Capsule())
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var summaryRow: some View {
        if model.mode == .queue && !model.isSearching && model.hasLibrary {
            // 空列表已经有居中的空状态，不再重复一行「列表为空」
            if !model.upNext.isEmpty {
                queueSummaryRow
            }
        } else if model.mode == .lyrics && !model.isSearching && model.hasLibrary {
            // 歌词页里已经有「同步歌词 · 歌手」这一行，不再重复音乐库统计
            EmptyView()
        } else if !model.summaryText.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: model.isScanning ? "arrow.triangle.2.circlepath" : "info.circle")
                    .font(.system(size: 9))
                Text(model.isSearching ? "找到 \(model.searchResults.count) 首" : model.summaryText)
                    .font(.system(size: 9.5))
                    .lineLimit(1)
                Spacer(minLength: 2)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
    }

    private var queueSummaryRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "list.bullet")
                .font(.system(size: 9))
            Text(model.upNext.isEmpty ? "待播放列表为空" : "接下来 \(model.upNext.count) 首")
                .font(.system(size: 9.5))
                .lineLimit(1)

            Spacer(minLength: 4)

            if !model.upNext.isEmpty {
                Button {
                    model.clearQueue()
                } label: {
                    Text("清空")
                        .font(.system(size: 9.5))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("清空待播放列表")
                .accessibilityLabel("清空待播放列表")
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if !model.hasLibrary {
            emptyState(
                icon: "music.note.list",
                title: "还没有音乐文件夹",
                subtitle: "选择一个本地文件夹，ClipStats 会扫描其中的音乐并按文件夹分类。",
                actionTitle: "选择文件夹…",
                action: { model.addFolders() }
            )
        } else if model.isSearching {
            if model.searchResults.isEmpty {
                emptyState(
                    icon: "magnifyingglass",
                    title: "没有匹配的曲目",
                    subtitle: "换个关键字试试，搜索只匹配文件名与文件夹名。",
                    actionTitle: nil,
                    action: nil
                )
            } else {
                trackList(model.searchResults, showsFolder: true)
            }
        } else if model.mode == .queue {
            queueContent
        } else if model.mode == .lyrics {
            lyricsContent
        } else if let folder = model.selectedFolder {
            folderDetail(folder)
        } else if model.mode == .all {
            if model.allTracks.isEmpty {
                noTracksState
            } else {
                trackList(model.allTracks, showsFolder: true)
            }
        } else if model.folderGroups.isEmpty {
            noTracksState
        } else {
            folderList
        }
    }

    private var noTracksState: some View {
        Group {
            if model.isScanning {
                emptyState(
                    icon: "arrow.triangle.2.circlepath",
                    title: "正在扫描音乐…",
                    subtitle: "文件夹较大时会需要几秒钟。",
                    actionTitle: nil,
                    action: nil
                )
            } else {
                emptyState(
                    icon: "music.note",
                    title: "没有找到可播放的音乐",
                    subtitle: "支持 MP3 / M4A / AAC / ALAC / WAV / AIFF / CAF / FLAC；OGG、Opus、WMA、APE 需要转码。",
                    actionTitle: "重新扫描",
                    action: { model.rescan() }
                )
            }
        }
    }

    private var folderList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(model.folderRows) { row in
                    switch row.kind {
                    case .root(let path, let name):
                        rootHeader(name: name, path: path)
                    case .folder(let folder):
                        MusicFolderRow(
                            folder: folder,
                            hovered: model.hoveredFolderID == folder.id,
                            onOpen: { model.openFolder(folder) },
                            onHover: { model.setHoveredFolder($0 ? folder.id : nil) }
                        )
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { _ in
            model.clearHover()
        }
        .frame(maxHeight: .infinity)
    }

    private func rootHeader(name: String, path: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "internaldrive")
                .font(.system(size: 9))
            Text(name)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(path)
            // 单根目录时路径只是噪音；多根目录才需要它来区分同名文件夹
            if model.isMultiRoot {
                Text(path)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    private func folderDetail(_ folder: MusicFolder) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    model.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(LiquidGlassIconButtonStyle())
                .help("返回文件夹列表")
                .accessibilityLabel("返回文件夹列表")

                VStack(alignment: .leading, spacing: 1) {
                    Text(folder.folderKey.isEmpty ? "根目录" : folder.folderKey)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text("\(folder.rootName) · \(folder.tracks.count) 首")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 2)

            trackList(folder.tracks, showsFolder: false)
        }
    }

    private func trackList(_ tracks: [MusicTrack], showsFolder: Bool) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(tracks) { track in
                    MusicTrackRow(
                        track: track,
                        durationText: model.durationText(for: track),
                        isCurrent: model.currentTrack?.id == track.id,
                        isPlaying: model.isPlaying && model.currentTrack?.id == track.id,
                        subtitle: showsFolder ? subtitle(for: track) : nil,
                        hovered: model.hoveredTrackID == track.id,
                        onPlay: { model.play(track) },
                        onHover: { model.setHoveredTrack($0 ? track.id : nil) },
                        onAppear: { model.requestDurationIfNeeded(for: track) },
                        onEnqueue: { model.enqueue(track) },
                        justQueued: model.recentlyQueuedTrackID == track.id
                    )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { _ in
            model.clearHover()
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var queueContent: some View {
        if model.upNext.isEmpty {
            emptyState(
                icon: "list.bullet",
                title: "待播放列表是空的",
                subtitle: model.currentTrack == nil
                    ? "点曲目左侧的 + 先排几首，再按播放开始。"
                    : "在任意曲目左侧点 +，它就会插到当前播放的下一首。",
                actionTitle: nil,
                action: nil
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(model.upNext.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(
                            track: track,
                            durationText: model.durationText(for: track),
                            isCurrent: false,
                            isPlaying: false,
                            subtitle: subtitle(for: track),
                            hovered: model.hoveredTrackID == track.id,
                            onPlay: { model.playQueueTrack(track) },
                            onHover: { model.setHoveredTrack($0 ? track.id : nil) },
                            onAppear: { model.requestDurationIfNeeded(for: track) },
                            queuePosition: index + 1,
                            onRemove: { model.removeFromQueue(track) }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { _ in
                model.clearHover()
            }
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var lyricsContent: some View {
        if model.currentTrack == nil {
            emptyState(
                icon: "text.quote",
                title: "还没有在播放",
                subtitle: "播放歌曲后，这里会显示与音频同名的 .lrc 歌词。",
                actionTitle: nil,
                action: nil
            )
        } else if model.lyricsLoading {
            VStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                Text("正在读取歌词…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let lyrics = model.lyrics {
            MusicLyricsView(
                lyrics: lyrics,
                elapsed: model.displayElapsed,
                onSeek: { model.seek(to: $0) }
            )
            .id(model.currentTrack?.id ?? "")
        } else {
            emptyState(
                icon: "text.badge.xmark",
                title: "没有找到歌词",
                subtitle: "在音频文件旁放一个同名的 .lrc 文件，就能显示同步歌词。",
                actionTitle: "重新读取",
                action: { model.reloadLyrics() }
            )
        }
    }

    private func subtitle(for track: MusicTrack) -> String {
        let folder = track.folderKey.isEmpty ? "根目录" : track.folderKey
        return model.isMultiRoot ? "\(track.rootName) / \(folder)" : folder
    }

    private func emptyState(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: .controlBackgroundColor)
                        .opacity(colorScheme == .dark ? 0.24 : 0.42))
                    .frame(width: 70, height: 70)
                    .overlay(
                        Circle().strokeBorder(LiquidGlassStyle.rimStrokeGradient(for: colorScheme), lineWidth: 0.9)
                    )
                    .shadow(color: Color.accentColor.opacity(0.10), radius: 12, y: 4)

                Image(systemName: icon)
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(LiquidGlassStyle.accentGradient)
            }

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(LiquidGlassButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 30)
    }

    // MARK: - 底部播放器

    private var transport: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.currentTrack?.title ?? "未在播放")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .help(model.currentTrack?.path ?? "")
                    Text(currentSubtitle)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text("\(model.elapsedText) / \(model.durationText)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            MusicSlider(
                progress: model.progressValue,
                enabled: model.duration > 0,
                accessibilityName: "播放进度",
                onBegin: { model.beginScrub() },
                onChanged: { model.updateScrub($0) },
                onEnd: { model.endScrub() }
            )

            HStack(spacing: 7) {
                Button {
                    model.previous()
                } label: {
                    Image(systemName: "backward.fill")
                }
                .buttonStyle(LiquidGlassIconButtonStyle())
                .disabled(model.currentTrack == nil)
                .opacity(model.currentTrack == nil ? 0.35 : 1)
                .help("上一首")
                .accessibilityLabel("上一首")

                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle().fill(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.13))
                        )
                        .overlay(
                            Circle().strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.8)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canStartPlayback)
                .opacity(model.canStartPlayback ? 1 : 0.35)
                .help(model.isPlaying ? "暂停" : "播放")
                .accessibilityLabel(model.isPlaying ? "暂停" : "播放")

                Button {
                    model.next()
                } label: {
                    Image(systemName: "forward.fill")
                }
                .buttonStyle(LiquidGlassIconButtonStyle())
                .disabled(model.currentTrack == nil)
                .opacity(model.currentTrack == nil ? 0.35 : 1)
                .help("下一首")
                .accessibilityLabel("下一首")

                Spacer(minLength: 6)

                Image(systemName: model.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .help("音量")

                MusicSlider(
                    progress: model.volume,
                    enabled: true,
                    accessibilityName: "音量",
                    onBegin: { model.defocusSearch() },
                    onChanged: { model.setVolume($0) },
                    onEnd: {}
                )
                .frame(width: 78)
            }

            if let error = model.errorText {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text(error)
                        .font(.system(size: 9.5))
                        .lineLimit(2)
                    Spacer(minLength: 2)
                    Button {
                        model.clearError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold))
                            .padding(3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(Color.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var currentSubtitle: String {
        guard let track = model.currentTrack else {
            return model.upNext.isEmpty
                ? "选择一首开始播放"
                : "待播放 \(model.upNext.count) 首，点播放开始"
        }
        if track.folderKey.isEmpty { return track.rootName }
        return model.isMultiRoot
            ? "\(track.rootName) / \(track.folderKey)"
            : track.folderKey
    }
}

// MARK: - 文件夹行

private struct MusicFolderRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let folder: MusicFolder
    let hovered: Bool
    let onOpen: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0xFF9F0A), Color(hex: 0xF38B00)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                LiquidGlassStyle.surfaceGloss(for: colorScheme)
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(leafTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitleText)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor)
                    .opacity(colorScheme == .dark ? (hovered ? 0.34 : 0.15) : (hovered ? 0.60 : 0.26)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    hovered
                        ? LiquidGlassStyle.rimStrokeGradient(for: colorScheme)
                        : LiquidGlassStyle.cardRimStroke(for: colorScheme),
                    lineWidth: hovered ? 0.85 : 0.55
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .onHover { onHover($0) }
        .animation(.easeOut(duration: 0.16), value: hovered)
        .help(folder.folderKey.isEmpty ? folder.rootName : folder.folderKey)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(leafTitle)，\(folder.tracks.count) 首")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("打开")) { onOpen() }
    }

    private var leafTitle: String {
        guard !folder.folderKey.isEmpty else { return "根目录" }
        return (folder.folderKey as NSString).lastPathComponent
    }

    private var subtitleText: String {
        guard !folder.folderKey.isEmpty else { return "\(folder.tracks.count) 首" }
        let parent = (folder.folderKey as NSString).deletingLastPathComponent
        return parent.isEmpty
            ? "\(folder.tracks.count) 首"
            : "\(parent) · \(folder.tracks.count) 首"
    }
}

// MARK: - 曲目行

private struct MusicTrackRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let track: MusicTrack
    let durationText: String
    let isCurrent: Bool
    let isPlaying: Bool
    let subtitle: String?
    let hovered: Bool
    let onPlay: () -> Void
    let onHover: (Bool) -> Void
    let onAppear: () -> Void
    /// 「待播放」列表里的序号；普通曲库里为 nil
    var queuePosition: Int? = nil
    /// 有值时左侧显示 +，把曲目插到当前播放的下一首
    var onEnqueue: (() -> Void)? = nil
    /// 有值时右侧显示移除按钮（仅待播放列表）
    var onRemove: (() -> Void)? = nil
    /// 刚加入待播放：+ 短暂显示为对勾
    var justQueued: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            if let onEnqueue {
                enqueueButton(action: onEnqueue)
            }

            ZStack {
                if let queuePosition {
                    Color.primary.opacity(0.055)
                    Text("\(queuePosition)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else if isCurrent {
                    LinearGradient(
                        colors: [Color(hex: 0x0A84FF), Color(hex: 0x5E5CE6)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    Color.primary.opacity(0.06)
                }

                if queuePosition == nil {
                    Image(systemName: isCurrent ? (isPlaying ? "speaker.wave.2.fill" : "play.fill") : "music.note")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                }
            }
            .frame(width: 30, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isCurrent
                            ? AnyShapeStyle(Color.white.opacity(0.28))
                            : AnyShapeStyle(LiquidGlassStyle.cardRimStroke(for: colorScheme)),
                        lineWidth: 0.6
                    )
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 12.5, weight: isCurrent ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            Text(durationText)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            if let onRemove {
                removeButton(action: onRemove)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor)
                        .opacity(colorScheme == .dark ? (hovered ? 0.34 : 0.15) : (hovered ? 0.60 : 0.26)))
                if isCurrent {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                }
                if hovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.055))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isCurrent || hovered
                        ? LiquidGlassStyle.rimStrokeGradient(for: colorScheme)
                        : LiquidGlassStyle.cardRimStroke(for: colorScheme),
                    lineWidth: isCurrent || hovered ? 0.85 : 0.55
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { onPlay() }
        .onHover { onHover($0) }
        .onAppear(perform: onAppear)
        .animation(.easeOut(duration: 0.16), value: hovered)
        .help(track.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("播放")) { onPlay() }
        .modifier(TrackRowAccessibilityActions(onEnqueue: onEnqueue, onRemove: onRemove))
    }

    private var accessibilityText: String {
        let prefix = queuePosition.map { "第 \($0) 首，" } ?? ""
        return "\(prefix)\(track.title)，\(durationText)"
    }

    private func enqueueButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: justQueued ? "checkmark" : "plus")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(justQueued ? Color.accentColor : Color.primary.opacity(0.58))
                .frame(width: 21, height: 21)
                .background(Circle().fill(Color.primary.opacity(0.075)))
                .overlay(
                    Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
        .opacity(isCurrent ? 0.32 : 1)
        .help(isCurrent ? "正在播放" : "加入待播放")
        .accessibilityLabel(isCurrent ? "正在播放" : "加入待播放")
    }

    private func removeButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(hovered ? 0.72 : 0.48))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(hovered ? 0.13 : 0.075)))
                .overlay(
                    Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("从待播放移除")
        .accessibilityLabel("从待播放移除")
    }

}

private struct TrackRowAccessibilityActions: ViewModifier {
    let onEnqueue: (() -> Void)?
    let onRemove: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onEnqueue, let onRemove {
            content
                .accessibilityAction(named: Text("加入待播放")) { onEnqueue() }
                .accessibilityAction(named: Text("从待播放移除")) { onRemove() }
        } else if let onEnqueue {
            content.accessibilityAction(named: Text("加入待播放")) { onEnqueue() }
        } else if let onRemove {
            content.accessibilityAction(named: Text("从待播放移除")) { onRemove() }
        } else {
            content
        }
    }
}

// MARK: - 自定义滑杆（进度 / 音量共用）

private struct MusicSlider: View {
    let progress: Double
    var enabled: Bool = true
    var accessibilityName: String = "进度"
    var onBegin: () -> Void
    var onChanged: (Double) -> Void
    var onEnd: () -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let clamped = min(max(progress, 0), 1)
            let filled = width * clamped
            let thumb: CGFloat = 9

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 3.5)

                Capsule()
                    .fill(enabled ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.18))
                    .frame(width: filled, height: 3.5)

                Circle()
                    .fill(Color.white)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .offset(x: min(max(0, filled - thumb / 2), width - thumb))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled else { return }
                        onBegin()
                        onChanged(min(max(value.location.x / width, 0), 1))
                    }
                    .onEnded { _ in
                        guard enabled else { return }
                        onEnd()
                    }
            )
        }
        .frame(height: 14)
        .opacity(enabled ? 1 : 0.55)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityName))
        .accessibilityValue(Text("\(Int((min(max(progress, 0), 1)) * 100))%"))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            let step = 0.05
            let next = direction == .increment ? progress + step : progress - step
            onBegin()
            onChanged(min(max(next, 0), 1))
            onEnd()
        }
    }
}
