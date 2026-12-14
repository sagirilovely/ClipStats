import SwiftUI

/// 歌词页：同步歌词高亮当前行并自动滚动；没有时间轴的纯文本歌词只做静态浏览。
struct MusicLyricsView: View {
    let lyrics: MusicLyrics
    let elapsed: Double
    let onSeek: (Double) -> Void

    private var activeIndex: Int? { lyrics.activeIndex(at: elapsed) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 2)

            ScrollViewReader { proxy in
                ScrollView {
                    // 歌词通常只有几十到几百行，用 VStack 让所有行都有 id，
                    // 打开歌词页时能可靠地直接滚到当前行（LazyVStack 未实例化的行可能滚不到）。
                    VStack(spacing: 2) {
                        ForEach(lyrics.lines) { line in
                            if line.text.isEmpty {
                                Color.clear
                                    .frame(height: 10)
                            } else {
                                lineView(line)
                                    .id(line.id)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 22)
                }
                .onAppear {
                    scroll(to: activeIndex, with: proxy, animated: false)
                }
                .onChange(of: activeIndex) { _ in
                    scroll(to: activeIndex, with: proxy, animated: true)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var header: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: lyrics.isSynced ? "arrow.down.to.line" : "text.alignleft")
                    .font(.system(size: 9))
                Text(lyrics.isSynced ? "同步歌词" : "纯文本歌词")
                if let artist = lyrics.metadata.artist, !artist.isEmpty {
                    Text("·")
                    Text(artist)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)

            if let album = lyrics.metadata.album, !album.isEmpty {
                Text(album)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func lineView(_ line: LyricLine) -> some View {
        let isActive = lyrics.isSynced && line.id == activeIndex
        return Text(line.text)
            .font(.system(size: 14.5, weight: isActive ? .semibold : .regular))
            .foregroundStyle(
                lyrics.isSynced
                    ? (isActive ? Color.primary : Color.primary.opacity(0.62))
                    : Color.primary.opacity(0.82)
            )
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(isActive ? 0.09 : 0))
            )
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.2), value: isActive)
            .contentShape(Rectangle())
            .onTapGesture {
                if let time = line.time { onSeek(time) }
            }
            .help(line.time != nil ? "跳到这一句" : "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.text)
            .accessibilityAddTraits(line.time != nil ? .isButton : [])
            .accessibilityAction(named: Text("跳到这一句")) {
                if let time = line.time { onSeek(time) }
            }
    }

    private func scroll(to index: Int?, with proxy: ScrollViewProxy, animated: Bool) {
        guard let index else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) {
                proxy.scrollTo(index, anchor: .center)
            }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }
}
